-- BetterAHDB plugin: under the materials of the recipe selected in the professions window, what one craft costs, what
-- its result sells for at the auction house and the profit, from BetterAHDB's prices:
--   - a material costs the cheaper of its lowest price in the last scan of your faction's AH and what a merchant sells
--     it for, with this character's reputation discount (thread, vials, flux...: remembered when talking to merchants,
--     see Merchant prices below);
--   - the result sells for its lowest price in that same scan, times how many one craft makes (the minimum when it
--     varies); enchants make no item: only their materials show;
--   - profit = sale minus the AH cut minus the materials (the deposit isn't counted).
-- Hovering the lines lists each material's cost and, under it, its known prices for one, cheapest first.
-- /bahdb crafting [on|off].
-- Same place as Auctionator's crafting lines: with Auctionator these go right below its.
local addonName = ...
local B = BetterAHDB
if not B:RegisterPlugin(addonName, 1) then return end

local AH_CUT = 0.05 -- faction AH cut on WoW Forever (Auctionator's value)
local LINE_H = 16
local WHITE, GREY, RED = "|cFFFFFFFF", "|cFF808080", "|cFFFF4040"

-- BetterAHDB_CraftingDB (account wide) = {
--   show = lines on or off,
--   paid = "Name-world" -> itemID -> lowest unit price that character saw at a merchant (its discounts included),
--   base = merchant side ("Alliance", "Horde", "Neutral") -> itemID -> lowest unit price without discount,
-- }
-- Unit prices in copper, can have decimals (some merchants sell stacks of 5).
local db

-- Merchant prices ---------------------------------------------------------------------------------------------------
-- Items a merchant has without limit and for gold only. The price a merchant shows already has the character's
-- reputation discount with the merchant's faction, so what a character saw is exact for it. The game doesn't say a
-- merchant's faction, so a character that never visited a merchant pays the price without discount there (the most
-- it can cost): base, worked out from the reaction of the merchant to whoever saw it.
-- The lowest price seen is kept: a merchant that raises a price or stops selling the item isn't noticed.

-- Reputation discount on WoW Forever: 10% from Honored up, none at Friendly (measured by What's Training on 1.60.1;
-- Revered and Exalted unchecked). reaction: UnitReaction level, 6 = Honored.
local function discount(reaction) return reaction and reaction >= 6 and 0.10 or 0 end

local function charKey() return UnitName("player") .. "-" .. (B.world or B:WorldKey()) end

local function keepLower(t, k, v)
  if not t[k] or v < t[k] then t[k] = v end
end

local GetMerchantItemInfo = GetMerchantItemInfo or function(i)
  local info = C_MerchantFrame.GetItemInfo(i)
  if info then
    return info.name, info.texture, info.price, info.stackCount, info.numAvailable, info.isPurchasable, info.isUsable,
           info.hasExtendedCost
  end
end

local refresh -- the lines, when the professions window shows (Display below)

local function readMerchant()
  if not db then return end
  local side = UnitFactionGroup("npc") or "Neutral" -- goblin merchants belong to no side
  local off = discount(UnitReaction("npc", "player"))
  local key = charKey()
  db.paid[key] = db.paid[key] or {}
  db.base[side] = db.base[side] or {}
  local paid, base = db.paid[key], db.base[side]
  for i = 1, GetMerchantNumItems() do
    local itemID = GetMerchantItemID(i)
    local _, _, price, stack, available, _, _, extendedCost = GetMerchantItemInfo(i)
    if itemID and price and price > 0 and available == -1 and not extendedCost then
      stack = math.max(stack or 1, 1)
      keepLower(paid, itemID, price / stack)
      keepLower(base, itemID, math.floor(price / (1 - off) + 0.5) / stack)
    end
  end
  refresh()
end

-- What merchants sell the item for to this character, unit prices: the lowest without discount at merchants of its side
-- or neutral ones, and the lowest it saw itself when cheaper than that (a reputation discount) or the only one known,
-- with that discount (0 to 1). Each nil when unknown.
local function merchantPrices(itemID)
  local own = db.paid[charKey()]
  local paid = own and own[itemID]
  local base
  for _, side in ipairs({B:PlayerFaction(), "Neutral"}) do
    local b = db.base[side] and db.base[side][itemID]
    if b and (not base or b < base) then base = b end
  end
  if paid and base and paid >= base then paid = nil end
  return base, paid, paid and base and 1 - paid / base or 0
end

-- Prices ------------------------------------------------------------------------------------------------------------

-- Lowest unit buyout in the last scan of the house that saw the item, and that scan's time; nil if never seen or it
-- only had bids.
local function ahPrice(itemID, houseKey)
  local p = B:LastPrice(itemID, houseKey)
  if p and p[2] > 0 then return p[2], p[1] end
end

-- A material's known unit prices, cheapest first: {unit = the cheapest, known = {{unit, label, order, AH scan time},
-- ...}}; nil if none.
-- On a tie the merchant goes first (always there, unlike the AH's lowest auction).
local function materialPrice(itemID, houseKey)
  local known = {}
  local base, paid, off = merchantPrices(itemID)
  if paid then
    known[#known + 1] = {paid, off > 0.005 and ("merchant -%d%%"):format(off * 100 + 0.5) or "merchant", 1}
  end
  if base then known[#known + 1] = {base, "merchant", 2} end
  local ah, ts = ahPrice(itemID, houseKey)
  if ah then known[#known + 1] = {ah, "AH", 3, ts} end
  if #known == 0 then return end
  table.sort(known, function(a, b)
    if a[1] ~= b[1] then return a[1] < b[1] end
    return a[3] < b[3]
  end)
  return {unit = known[1][1], known = known}
end

-- The selected recipe's numbers, nil when it has no materials (or no recipe is selected):
-- {materials = {{itemID, qty, price (see materialPrice, nil without)}, ...}, cost, missing (materials without price),
-- output (itemID or nil), count, sale (unit, nil without AH price), saleTs}
local function calc(form)
  local info = form:GetRecipeInfo()
  if not info then return end
  local schematic = C_TradeSkillUI.GetRecipeSchematic(info.recipeID, false, form:GetCurrentRecipeLevel())
  if not schematic then return end
  local houseKey = B:HouseKey(B:PlayerFaction())
  local r = {materials = {}, cost = 0, missing = 0}
  for _, slot in ipairs(schematic.reagentSlotSchematics) do
    if slot.reagentType == Enum.CraftingReagentType.Basic then
      -- a slot can take any of several items: the cheapest one with a price
      local best
      for _, reagent in ipairs(slot.reagents) do
        if reagent.itemID then
          local p = materialPrice(reagent.itemID, houseKey)
          if not best or (p and (not best.price or p.unit < best.price.unit)) then
            best = {itemID = reagent.itemID, qty = slot.quantityRequired, price = p}
          end
        end
      end
      if best then
        r.materials[#r.materials + 1] = best
        if best.price then
          r.cost = r.cost + best.price.unit * best.qty
        else
          r.missing = r.missing + 1
        end
      end
    end
  end
  if #r.materials == 0 then return end

  r.output = schematic.outputItemID
  if not r.output and not info.isEnchantingRecipe then
    local out = C_TradeSkillUI.GetRecipeOutputItemData(info.recipeID)
    r.output = out and (out.itemID or B:ItemIDFromLink(out.hyperlink))
  end
  r.count = math.max(schematic.quantityMin or 1, 1)
  if r.output then r.sale, r.saleTs = ahPrice(r.output, houseKey) end
  return r
end

-- Display -----------------------------------------------------------------------------------------------------------

local function money(c) return WHITE .. B:Money(c) .. "|r" end

local function lines(r)
  local out = {}
  if r.missing == #r.materials then
    out[1] = "Materials: " .. GREY .. "no prices (scan the AH)|r"
  else
    local cost = money(r.cost)
    if r.missing > 0 then cost = cost .. GREY .. (" + %d without price|r"):format(r.missing) end
    out[1] = "Materials: " .. cost
  end
  if not r.output then return out end

  local tag = r.count > 1 and (" x%d"):format(r.count) or ""
  if not r.sale then
    out[2] = "Sells for" .. tag .. ": " .. GREY .. "not seen at the AH|r"
    return out
  end
  out[2] = ("Sells for%s: %s %s(%s ago)|r"):format(tag, money(r.sale * r.count), GREY, B:Age(r.saleTs))
  if r.missing < #r.materials then
    local profit = math.floor(r.sale * r.count * (1 - AH_CUT) - r.cost + 0.5)
    local text = profit >= 0 and money(profit) or (RED .. "-" .. B:Money(-profit) .. "|r")
    if r.missing > 0 then text = "at most " .. text end
    out[3] = "Profit: " .. text
  end
  return out
end

local form, frame
local current -- numbers on show, for the tooltip

local function showTooltip(self)
  if not current then return end
  GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
  GameTooltip:AddLine(current.count > 1 and ("One craft (makes %d)"):format(current.count) or "One craft")
  for _, m in ipairs(current.materials) do
    local name = C_Item.GetItemInfo(m.itemID) or ("item " .. m.itemID)
    local p = m.price
    GameTooltip:AddDoubleLine(("%s x%d"):format(name, m.qty), p and B:Money(p.unit * m.qty) or (GREY .. "no price|r"),
                              1, 1, 1, 1, 1, 1)
    -- each known price for one, cheapest first
    for _, k in ipairs(p and p.known or {}) do
      local label = k[4] and (k[2] .. ", " .. B:Age(k[4]) .. " ago") or k[2]
      GameTooltip:AddDoubleLine("    " .. label, B:Money(k[1]) .. " each", 0.6, 0.6, 0.6, 0.6, 0.6, 0.6)
    end
  end
  GameTooltip:AddLine(" ")
  GameTooltip:AddLine(("Each material at its cheapest price: the lowest in the last scan at the %s AH, or a" ..
                         " merchant's (with the reputation discount this character got there). Profit after the %d%%" ..
                         " AH cut, without the deposit."):format(B:PlayerFaction(), AH_CUT * 100), 0.6, 0.6, 0.6, true)
  GameTooltip:Show()
end

-- Below the lowest of the window's material frames, or Auctionator's lines when they show.
local function place()
  local above = AuctionatorCraftingInfoProfessionsFrame
  if not (above and above:IsShown()) then
    above = form.Reagents
    local others = {form.OptionalReagents}
    for _, f in ipairs(form.extraSlotFrames or {}) do others[#others + 1] = f end
    for _, f in ipairs(others) do
      if f:IsShown() and f:GetBottom() and above:GetBottom() and f:GetBottom() < above:GetBottom() then above = f end
    end
  end
  frame:ClearAllPoints()
  frame:SetPoint("LEFT", form.Reagents, "LEFT", 0, -10)
  frame:SetPoint("TOP", above, "BOTTOM", 0, -5)
end

local function update()
  if not frame then return end
  current = nil
  if db and db.show then current = calc(form) end
  frame:SetShown(current ~= nil)
  if not current then return end
  place()
  local l = lines(current)
  frame.text:SetText(table.concat(l, "\n"))
  frame:SetHeight(LINE_H * #l)
end

function refresh()
  if form and form:IsVisible() then update() end
end

-- The professions window loads on demand (Blizzard_Professions).
local function setup()
  if frame or not (ProfessionsFrame and ProfessionsFrame.CraftingPage) then return end
  form = ProfessionsFrame.CraftingPage.SchematicForm
  frame = CreateFrame("Frame", nil, form)
  frame:SetSize(300, LINE_H)
  frame:SetFrameLevel(520) -- as Auctionator's: above the window's own frames
  frame:EnableMouse(true)
  frame.text = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  frame.text:SetPoint("TOPLEFT")
  frame.text:SetJustifyH("LEFT")
  frame.text:SetSpacing(1.5)
  frame:SetScript("OnEnter", showTooltip)
  frame:SetScript("OnLeave", GameTooltip_Hide)
  frame:Hide()
  -- Init runs for every recipe selected, once the form has it (the window's events can come before)
  hooksecurefunc(form, "Init", update)
  update()
end

B:On("ADDON_LOADED", function(_, name)
  if name == addonName then
    BetterAHDB_CraftingDB = BetterAHDB_CraftingDB or {}
    db = BetterAHDB_CraftingDB
    B:AddSettings(addonName, "Crafting", db, {
      {key = "show", label = "Cost and profit in the professions window", command = "crafting", default = true,
       tooltip = "Under the materials of the selected recipe: what one craft costs, what it sells for at your " ..
                 "faction's AH and the profit after the AH cut.",
       onChange = function() refresh() end},
    })
    db.vendor = nil -- first version's prices: without knowing whose discount they had
    db.paid, db.base = db.paid or {}, db.base or {}
  elseif name == "Blizzard_Professions" then
    setup()
  end
end)
B:On("TRADE_SKILL_SHOW", setup)
B:On("MERCHANT_SHOW", readMerchant)
B:On("MERCHANT_UPDATE", readMerchant)
B:Listen("SCAN_DONE", refresh)
B:Listen("HISTORY_CHANGED", refresh)
setup()
