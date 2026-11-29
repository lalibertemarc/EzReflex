-- EzReflex: when a player emotes at you (/bow, /wave, /hug...), your character answers with an emote of its own.
local _, ns = ...

BINDING_HEADER_EZREFLEX = "EzReflex"
BINDING_NAME_EZREFLEX_TOGGLE = "Turn answers on or off"

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff7fd4ffEzReflex|r: " .. msg)
end

local function Echo(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff9d9d9d(Reflex) " .. msg .. "|r")
end

local function Trim(s)
    return (s or ""):match("^%s*(.-)%s*$")
end

local function issecret(v)
    return issecretvalue and issecretvalue(v)
end

local function Plain(s)
    return (s:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"))
end

---------------------------------------------------------------------------
-- Names. Forever puts a surname where Era puts the realm ("First Surname", "First-Realm"); first names are
-- unique, so people are keyed by their lowercase first name.
---------------------------------------------------------------------------
local function FirstName(name)
    return name:match("^[^%s%-]+") or name
end

function ns.Key(name)
    return strlower(FirstName(name))
end

local function MyKey()
    local name = UnitName("player")
    if name and not issecret(name) then return ns.Key(name) end
end

---------------------------------------------------------------------------
-- API compat (C_ChatInfo first, old global as fallback). Emotes from timers are fine on Forever; chat text
-- isn't, so EzReflex never sends any.
---------------------------------------------------------------------------
local function PerformEmote(token, target)
    if C_ChatInfo and C_ChatInfo.PerformEmote then
        return C_ChatInfo.PerformEmote(token, target, true) -- true: no "can't do that while moving" error
    end
    DoEmote(token, target)
    return true
end

-- Encounters and similar lock addon chat and emotes (C_ChatInfo.InChatMessagingLockdown).
local function ChatLocked()
    return C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown()
end

---------------------------------------------------------------------------
-- Emote catalog from the client's EMOTEn_TOKEN / EMOTEn_CMDn globals
---------------------------------------------------------------------------
ns.emotes = {}   -- token -> slash command without "/" ("BOW" -> "bow")
local byCmd = {} -- command or alias, lowercase without "/" -> token

local function Command(s)
    return (s:gsub("^/", ""):lower())
end

local function BuildCatalog()
    for i = 1, MAXEMOTEINDEX or 700 do
        local token, cmd = _G["EMOTE" .. i .. "_TOKEN"], _G["EMOTE" .. i .. "_CMD1"]
        if token and cmd then
            ns.emotes[token] = ns.emotes[token] or Command(cmd)
            local j = 1
            while _G["EMOTE" .. i .. "_CMD" .. j] do
                local alias = Command(_G["EMOTE" .. i .. "_CMD" .. j])
                byCmd[alias] = byCmd[alias] or token
                j = j + 1
            end
        end
    end
end

-- Token for "bow", "/bow" or "BOW"; nil if this client has no such emote.
function ns.FindToken(name)
    local token = byCmd[Command(name)]
    if token then return token end
    local upper = name:gsub("^/", ""):upper()
    if ns.emotes[upper] or not next(ns.emotes) then return upper end
end

-- Group events by token, and by the names you can type for them ("levelup", "quest"...).
ns.events, ns.eventNames = {}, {}
for _, event in ipairs(ns.EVENTS) do
    ns.events[event.token] = event
    for _, name in ipairs(event.names) do ns.eventNames[name] = event.token end
end

-- What you can be answering: an emote, or a group event.
local function FindIncoming(name)
    return ns.eventNames[Command(name)] or ns.FindToken(name)
end

local function Label(token)
    if ns.events[token] then return ns.events[token].label end
    return "/" .. (ns.emotes[token] or token:lower())
end

local function Labels(list)
    local out = {}
    for i, token in ipairs(list) do out[i] = Label(token) end
    return table.concat(out, ", ")
end

-- Leaves out answers this client doesn't have (Forever and Era emote lists differ a little).
local function Known(list)
    if not next(ns.emotes) then return list end
    local out = {}
    for _, token in ipairs(list) do
        if ns.emotes[token] then out[#out + 1] = token end
    end
    return out
end

---------------------------------------------------------------------------
-- Recognising an incoming text emote
---------------------------------------------------------------------------
local compiled = {} -- { token, patterns }

local function Compile()
    for _, entry in ipairs(ns.INCOMING) do
        local pats = {}
        for i = 2, #entry do pats[#pats + 1] = "%f[%w]" .. Plain(entry[i]) .. "%f[%W]" end
        compiled[#compiled + 1] = { token = entry[1], patterns = pats }
    end
end

-- A letter, digit or byte of a UTF-8 letter, for cutting a name out as a whole word.
local NAME_EDGE = "[^%w\128-\255]"

-- The emote token of a text emote line aimed at you ("Bob bows before you."), or nil. The sender's name is
-- taken out first, so a "Bows" in a name can't count.
function ns.Identify(text, sender)
    local msg = " " .. strlower(text) .. " "
    for word in strlower(sender or ""):gmatch("[^%s%-]+") do
        msg = msg:gsub("(" .. NAME_EDGE .. ")" .. Plain(word) .. "(" .. NAME_EDGE .. ")", "%1%2")
    end
    if not msg:find("%f[%a]your?%f[%A]") then return end
    for _, entry in ipairs(compiled) do
        for _, pat in ipairs(entry.patterns) do
            if msg:find(pat) then return entry.token end
        end
    end
end

---------------------------------------------------------------------------
-- What to answer
---------------------------------------------------------------------------
-- "cold" or "warm" from EzAcquaintances' Book for this character (read only), plus why; nil when neither.
-- name: their full name when known. The book keys people by "first surname" (first names aren't unique in
-- Forever), so it's asked through its API; a first name alone finds them only when nobody else has it.
local function BookMood(key, name)
    if not EzReflexDB.acquaintances then return end
    local api = EzAcquaintancesAPI
    local p = api and api.Person and api.Person(name or key)
    if type(p) ~= "table" then return end
    local tags = type(p.tags) == "table" and p.tags or {}
    for tag in pairs(ns.COLD_TAGS) do
        if tags[tag] then return "cold", tag end
    end
    if ns.COLD_RELS[p.rel] then return "cold", p.rel end
    for tag in pairs(ns.WARM_TAGS) do
        if tags[tag] then return "warm", tag end
    end
    if ns.WARM_RELS[p.rel] then return "warm", p.rel end
end

-- Total RP 3 (optional, read only). TRP3 keeps the relation you set per profile of theirs, in your current
-- TRP3 profile; people are found by TRP3's own character ID: "First Surname" in Forever, "Name-Realm" in Era.
-- Every call into it is pcall'd: it's someone else's addon and may not be set up yet.
local function Trp3()
    local api = TRP3_API
    local reg = type(api) == "table" and api.register
    local rel = type(reg) == "table" and reg.relation
    if type(rel) == "table" and rel.getRelation and rel.getRelationList and reg.getUnitIDProfileID then
        return api, reg, rel
    end
end

-- TRP3's character ID for a name from chat or a unit ("First Surname"; Era: "Name-Realm", or "Name Realm" as
-- PlayerUnit builds it, or a bare name on your realm).
local function Trp3ID(name)
    if type(name) ~= "string" or name == "" or issecret(name) then return end
    if ns.ERA then
        local first, realm = name:match("^([^%s%-]+)[%s%-]*(.*)$")
        if not first then return end
        name = realm ~= "" and first .. "-" .. realm or first
    end
    local util = TRP3_NameUtil
    if type(util) == "table" and util.GetQualifiedNameFromString then
        local ok, id = pcall(util.GetQualifiedNameFromString, name)
        if ok and type(id) == "string" then return id end
        return
    end
    return name
end

-- A relation's name as TRP3 shows it ("Friend", or what you called your own).
local function Trp3Label(info)
    if type(info.name) == "string" and info.name ~= "" then return info.name end
    local loc = TRP3_API and TRP3_API.loc
    if type(loc) == "table" and loc.GetText then
        local ok, text = pcall(loc.GetText, loc, "REG_RELATION_" .. info.id)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    return info.id:sub(1, 1) .. info.id:sub(2):lower()
end

-- What a relation means to EzReflex: "warm", "cold" or "none", and whether it's your own choice.
function ns.Trp3MoodOf(info)
    local own = EzReflexDB.trpMoods and EzReflexDB.trpMoods[info.id]
    if own then return own, true end
    if ns.TRP3_COLD[info.id] then return "cold" end
    if ns.TRP3_WARM[info.id] then return "warm" end
    if type(info.name) == "string" then
        local warm
        for word in info.name:lower():gmatch("%a+") do
            if ns.TRP3_COLD_WORDS[word] then return "cold" end
            warm = warm or ns.TRP3_WARM_WORDS[word]
        end
        if warm then return "warm" end
    end
    return "none"
end

local function Trp3Mood(name)
    if not EzReflexDB.trp then return end
    local _, reg, rel = Trp3()
    local id = reg and Trp3ID(name)
    if not id then return end
    local ok, profileID = pcall(reg.getUnitIDProfileID, id)
    if not ok or not profileID then return end
    local ok2, info = pcall(rel.getRelation, profileID)
    if not ok2 or type(info) ~= "table" or type(info.id) ~= "string" or info.id == "NONE" then return end
    local mood = ns.Trp3MoodOf(info)
    if mood ~= "none" then return mood, Trp3Label(info) .. " (Total RP 3)" end
end

-- Cold from either source wins, then warm from either.
function ns.Mood(key, name)
    local bMood, bWhy = BookMood(key, name)
    if bMood == "cold" then return bMood, bWhy end
    local tMood, tWhy = Trp3Mood(name or key)
    if tMood == "cold" or not bMood then return tMood, tWhy end
    return bMood, bWhy
end

-- TRP3's relations in its own order, with what each means here; nil when TRP3 isn't loaded.
local function Trp3Relations()
    local _, _, rel = Trp3()
    if not rel then return end
    local ok, list = pcall(rel.getRelationList, true)
    if not ok or type(list) ~= "table" then return end
    local out = {}
    for _, info in ipairs(list) do
        if type(info) == "table" and type(info.id) == "string" and info.id ~= "NONE" then
            out[#out + 1] = info
        end
    end
    return out
end

-- Answers to an incoming emote, and where they come from.
function ns.Answers(token, mood)
    if mood == "cold" then
        if ns.events[token] and not EzReflexCharDB.cold then return Known(ns.COLD_EVENTS[token]), "cold set" end
        return Known(EzReflexCharDB.cold or ns.COLD), EzReflexCharDB.cold and "your cold set" or "cold set"
    end
    local own = EzReflexCharDB.reactions[token]
    if own then return Known(own), "yours" end
    if mood == "warm" and ns.WARM[token] then return Known(ns.WARM[token]), "warm set" end
    return Known(ns.REACTIONS[token] or {}), "default"
end

-- Every incoming emote EzReflex recognises, in INCOMING order, and the same as a set.
ns.incoming, ns.isIncoming = {}, {}
for _, entry in ipairs(ns.INCOMING) do
    ns.incoming[#ns.incoming + 1] = entry[1]
    ns.isIncoming[entry[1]] = true
end
for token in pairs(ns.events) do ns.isIncoming[token] = true end

local function Pick(list)
    return list[math.random(#list)]
end

---------------------------------------------------------------------------
-- Guards
---------------------------------------------------------------------------
local lastAnswer = -math.huge -- GetTime() of your last answer to anyone
local answered = {}           -- key -> GetTime() of your last answer to them
local sent = {}               -- key -> GetTime() you last emoted at them, by hand or by EzReflex
local heard = {}              -- key -> GetTime() they last emoted at you
local pending                 -- an answer is waiting on its timer

-- Forever can hand back the speed as a secret value (seen on a group member's level-up): then only falling counts.
local function Moving()
    local speed = GetUnitSpeed("player")
    if not issecret(speed) and type(speed) == "number" and speed > 0 then return true end
    if not IsFalling then return false end
    local falling = IsFalling()
    return not issecret(falling) and not not falling
end

-- Why you can't answer anyone right now, or nil; true as well when it's something that passes (combat, moving).
-- event: answering a group event, which goes out in combat too (objectives finish on a kill).
local function StateBlocked(event)
    local db = EzReflexDB
    if not db.enabled then return "EzReflex is off" end
    if UnitIsDeadOrGhost("player") then return "you're dead" end
    if ChatLocked() then return "emotes are locked here" end
    if db.combat and not event and (InCombatLockdown() or UnitAffectingCombat("player")) then return "you're in combat", true end
    if db.moving and Moving() then return "you're moving", true end
end

-- Why you wouldn't answer this emote from this person right now, or nil. An answer to a group event waits out
-- moving instead (see Answer).
local function Blocked(token, key, now)
    local db = EzReflexDB
    if db.emotes[token] == false then return "answers to " .. Label(token) .. " are switched off" end
    local event = ns.events[token] ~= nil
    local reason, passes = StateBlocked(event)
    if reason and not (passes and event) then return reason end
    if pending then return "already answering someone" end
    if now - lastAnswer < db.cooldown then
        return format("cooldown (%ds left)", math.ceil(db.cooldown - (now - lastAnswer)))
    end
    if key and answered[key] and now - answered[key] < db.personCooldown then
        return format("you answered them %ds ago", now - answered[key])
    end
    if key and sent[key] and now - sent[key] < db.pingPong then
        return format("you emoted at them %ds ago (ping-pong guard)", now - sent[key])
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
-- Your own text emote ("You bow before Bob."): remember whom it was aimed at, so their answer to it isn't
-- answered back. Checks the words against your target and people who emoted at you lately.
local function OwnEmote(text)
    local now = GetTime()
    local target = UnitExists("target") and UnitName("target")
    local targetKey = target and not issecret(target) and ns.Key(target)
    for word in strlower(text):gmatch("[^%s%p]+") do
        if word == targetKey or (heard[word] and now - heard[word] < ns.HEARD_TIME) then sent[word] = now end
    end
end

-- Emotes answer at name after a short pause and remembers it for the guards. event: a group event's answer,
-- which goes out in combat and keeps trying for ns.EVENT_WAIT while you're moving instead of dropping it.
local function Answer(key, name, answer, echo, event)
    pending = true
    local giveUp = GetTime() + (event and ns.EVENT_WAIT or 0)
    local function Try()
        if StateBlocked(event) then
            if GetTime() < giveUp then return C_Timer.After(1, Try) end
            pending = nil
            return
        end
        pending = nil
        if PerformEmote(answer, name) == false then return end
        local now = GetTime()
        lastAnswer, answered[key], sent[key] = now, now, now
        if EzReflexDB.echo then Echo(echo) end
    end
    C_Timer.After(ns.DELAY_MIN + math.random() * (ns.DELAY_MAX - ns.DELAY_MIN), Try)
end

local function OnTextEmote(text, sender, guid)
    if issecret(text) or issecret(sender) or type(text) ~= "string" or type(sender) ~= "string" then return end
    if sender == "" then return end
    local key = ns.Key(sender)
    if key == MyKey() then return OwnEmote(text) end
    -- Players only (pets and NPCs don't send text emotes today, but be sure).
    if type(guid) == "string" and not issecret(guid) and guid ~= "" and not guid:find("^Player") then return end
    local token = ns.Identify(text, sender)
    if not token then return end
    local now = GetTime()
    heard[key] = now
    if Blocked(token, key, now) then return end
    if math.random(100) > EzReflexDB.chance then return end
    local answers = ns.Answers(token, ns.Mood(key, sender))
    if #answers == 0 then return end
    local answer, name = Pick(answers), FirstName(sender)
    Answer(key, name, answer, format("You %s back at %s (they %s).", Label(answer), name, Label(token)))
end

---------------------------------------------------------------------------
-- Level-ups. The game only tells addons the level of units they have a token for, so EzReflex looks at your
-- group and target, keeps the last level it saw per person (this session) and counts a rise from that as a
-- level-up. Its first look at someone never is one.
---------------------------------------------------------------------------
local levels = {} -- key -> last level seen

local function PlayerUnit(unit)
    if not UnitExists(unit) or not UnitIsPlayer(unit) or UnitIsUnit(unit, "player") then return end
    local name, surname = UnitName(unit)
    local level = UnitLevel(unit)
    if issecret(name) or issecret(level) or type(name) ~= "string" or type(level) ~= "number" then return end
    if name == "" or name == UNKNOWNOBJECT or level <= 0 then return end -- not loaded yet, or "??" level
    -- Full name for the book: the surname in Forever (the realm in Era, which the book drops).
    local full = type(surname) == "string" and not issecret(surname) and surname ~= "" and name .. " " .. surname or name
    return ns.Key(name), name, level, full
end

local function Remember(unit)
    local key, _, level = PlayerUnit(unit)
    if key then levels[key] = level end
end

local function ForGroup(fn)
    local prefix = IsInRaid() and "raid" or "party"
    for i = 1, GetNumGroupMembers() do fn(prefix .. i) end
end

-- Only units EzReflex keeps up to date; a stale state from a mouseover could look like a change.
local function GroupToken(unit)
    return unit:find("^party%d") or unit:find("^raid%d")
end

-- Close enough to see your emote: in sight, and within ~28 yd where addons may check (out of combat).
local function Near(unit)
    if not UnitIsVisible(unit) then return false end
    return InCombatLockdown() or CheckInteractDistance(unit, 4) ~= false
end

local function OnUnitLevel(unit)
    if unit ~= "target" and not GroupToken(unit) then return end
    local key, name, level, full = PlayerUnit(unit)
    if not key then return end
    local old = levels[key]
    levels[key] = level -- the same person under two tokens (target and party1) only counts once
    if not old or level <= old or not Near(unit) then return end
    if Blocked(ns.LEVELUP, key, GetTime()) then return end
    local answers = ns.Answers(ns.LEVELUP, ns.Mood(key, full))
    if #answers == 0 then return end
    local answer, first = Pick(answers), FirstName(name)
    Answer(key, first, answer, format("You %s %s (level %d).", Label(answer), first, level), true)
end

---------------------------------------------------------------------------
-- Deaths in your group. The combat log is off limits on Forever, so EzReflex watches group members' health
-- and flags, keeps whether each was dead when it last looked and counts going from alive to dead as a death.
-- Its first look at someone never is one, nor is a feigned death or turning into a ghost.
---------------------------------------------------------------------------
local dead = {} -- key -> whether they were dead when last seen

-- Whether this unit is dead now, or nil when the game won't say.
local function IsDead(unit)
    local isDead = UnitIsDeadOrGhost(unit)
    if issecret(isDead) then return end
    if isDead and UnitIsFeignDeath then
        local feign = UnitIsFeignDeath(unit)
        if issecret(feign) then return end
        if feign then return false end
    end
    return isDead and true or false
end

local function RememberDeath(unit)
    local key = PlayerUnit(unit)
    local isDead = key and IsDead(unit)
    if isDead ~= nil then dead[key] = isDead end
end

local function OnUnitHealth(unit)
    if not GroupToken(unit) then return end
    local key, name, _, full = PlayerUnit(unit)
    if not key then return end
    local isDead = IsDead(unit)
    if isDead == nil then return end
    local was = dead[key]
    dead[key] = isDead -- the same person under two tokens (raid1 and party1) only counts once
    if not isDead or was ~= false or not Near(unit) then return end
    if Blocked(ns.DEATH, key, GetTime()) then return end
    local answers = ns.Answers(ns.DEATH, ns.Mood(key, full))
    if #answers == 0 then return end
    local answer, first = Pick(answers), FirstName(name)
    Answer(key, first, answer, format("You %s %s (they died).", Label(answer), first), true)
end

---------------------------------------------------------------------------
-- Buffs. UNIT_AURA's added auras name the caster's unit when the game has one for them (your target, group,
-- mouseover); in Forever the data can be secret, so every field is read through Readable. Era also sees the
-- combat log, so any player in range counts there. Only long effects count (not heals over time or shields),
-- never in combat, and each person is thanked once per ns.BUFF_GAP.
---------------------------------------------------------------------------
local thanked = {} -- key -> GetTime() you last answered a buff from them
local lastBuff     -- name of the last buff you thanked someone for, for "/reflex buffs skip" alone

local function Readable(v)
    if not issecret(v) then return v end
end

-- A spell's name in the client's language, or nil.
local function SpellName(id)
    if type(id) ~= "number" then return end
    local name
    if C_Spell and C_Spell.GetSpellName then
        name = C_Spell.GetSpellName(id)
    elseif GetSpellInfo then
        name = GetSpellInfo(id)
    end
    if type(name) == "string" and not issecret(name) and name ~= "" then return name end
end

-- Whether you skip thanking this buff (by name; every rank shares it).
local function Skipped(spell)
    return type(spell) == "string" and EzReflexDB.skipBuffs[strlower(spell)] ~= nil
end

-- Adds the default skipped buffs once, so one you allow again stays allowed.
local function SeedSkips()
    local db = EzReflexDB
    db.skipBuffs = db.skipBuffs or {}
    if db.skipBuffsSeeded then return end
    for _, buff in ipairs(ns.SKIP_BUFFS_DEFAULT) do
        local name = SpellName(buff.id) or buff.name
        db.skipBuffs[strlower(name)] = name
    end
    db.skipBuffsSeeded = true
end

-- spell: the buff's name when the game gave it (nil when secret).
local function OnBuff(key, name, full, spell)
    local now = GetTime()
    if key == MyKey() or (thanked[key] and now - thanked[key] < ns.BUFF_GAP) then return end
    if InCombatLockdown() or UnitAffectingCombat("player") then return end
    if Blocked(ns.BUFFED, key, now) then return end
    local answers = ns.Answers(ns.BUFFED, ns.Mood(key, full))
    if #answers == 0 then return end
    thanked[key] = now
    lastBuff = spell or lastBuff
    local answer, first = Pick(answers), FirstName(name)
    Answer(key, first, answer, format("You %s %s (they buffed you%s).", Label(answer), first,
        spell and ": " .. spell or ""), true)
end

local function OnAura(unit, info)
    if unit ~= "player" or type(info) ~= "table" or issecret(info) then return end
    local added = info.addedAuras
    if type(added) ~= "table" or issecret(added) then return end
    for _, a in ipairs(added) do
        if type(a) == "table" and not issecret(a) and Readable(a.isHelpful) then
            local src, duration = Readable(a.sourceUnit), Readable(a.duration)
            if type(src) == "string" and src ~= "player" and type(duration) == "number" and duration >= ns.BUFF_MIN then
                local spell = Readable(a.name)
                if type(spell) ~= "string" or spell == "" then spell = SpellName(Readable(a.spellId)) end
                local key, name, _, full = PlayerUnit(src)
                if key and not Skipped(spell) and UnitIsVisible(src) then return OnBuff(key, name, full, spell) end
            end
        end
    end
end

-- Era only (the combat log is restricted in Forever).
local function OnCombatLog()
    local _, sub, _, srcGUID, srcName, _, _, dstGUID, _, _, _, _, spell, _, auraType = CombatLogGetCurrentEventInfo()
    if sub ~= "SPELL_AURA_APPLIED" or auraType ~= "BUFF" or dstGUID ~= UnitGUID("player") then return end
    if type(srcGUID) ~= "string" or srcGUID == dstGUID or not srcGUID:find("^Player") then return end
    if type(srcName) ~= "string" or srcName == "" or Skipped(spell) then return end
    OnBuff(ns.Key(srcName), srcName, srcName, type(spell) == "string" and spell ~= "" and spell or nil)
end

-- /reflex buffs [skip|allow <buff>]: the buffs you never thank. A spell ID works too ("skip 6673");
-- "skip" alone skips the last buff you thanked someone for.
local function Buffs(rest)
    local db = EzReflexDB
    local what, arg = Trim(rest):match("^(%S*)%s*(.-)$")
    what = what:lower()
    if what == "" or what == "list" then
        local names = {}
        for _, name in pairs(db.skipBuffs) do names[#names + 1] = name end
        table.sort(names)
        Print(#names > 0 and "Buffs you never thank: " .. table.concat(names, ", ") .. "."
            or "You thank every buff (that lasts a while).")
        return Print("/reflex buffs skip <buff> - never thank it (alone: the last one you thanked);  buffs allow <buff>|all - thank it again")
    end
    local name = SpellName(tonumber(arg)) or arg
    if what == "skip" then
        if name == "" then name = lastBuff end
        if not name then return Print("Usage: /reflex buffs skip <buff name or spell ID> (alone: the last buff you thanked someone for, none yet).") end
        db.skipBuffs[strlower(name)] = name
        return Print(format("You won't thank anyone for %s any more. /reflex buffs allow %s takes it back.", name, name))
    elseif what == "allow" then
        if name:lower() == "all" then
            wipe(db.skipBuffs)
            return Print("You thank every buff again.")
        end
        local had = db.skipBuffs[strlower(name)]
        if not had then return Print(format("%s isn't on your skip list. /reflex buffs shows the list.",name ~= "" and name or "That")) end
        db.skipBuffs[strlower(name)] = nil
        return Print(format("You thank people for %s again.", had))
    end
    Print("Usage: /reflex buffs [skip|allow <buff>]")
end
ns.Buffs = Buffs

---------------------------------------------------------------------------
-- Questie's group announces. Questie sends real party/raid chat lines for objectives finished, quest-starting
-- items, quests taken, turned in and abandoned; EzReflex answers the ones from group members near you.
---------------------------------------------------------------------------
-- The group event token of a Questie announce line and the quest's name, or nil.
function ns.QuestieKind(text)
    local _, last = text:find(ns.QUESTIE_PREFIX)
    if not last then return end
    local rest = text:sub(last + 1)
    for _, rule in ipairs(ns.QUESTIE) do
        if rest:find(rule[2]) then
            return rule[1], rest:match(".*%[(.-)%]") or "a quest"
        end
    end
end

-- This person's unit in your group, or nil.
local function GroupUnit(key)
    local prefix = IsInRaid() and "raid" or "party"
    for i = 1, GetNumGroupMembers() do
        if PlayerUnit(prefix .. i) == key then return prefix .. i end
    end
end

local function OnQuestie(text, sender)
    if issecret(text) or issecret(sender) or type(text) ~= "string" or type(sender) ~= "string" then return end
    if sender == "" then return end
    local token, quest = ns.QuestieKind(text)
    if not token then return end
    local key = ns.Key(sender)
    if key == MyKey() then return end
    local unit = GroupUnit(key)
    if not unit or not Near(unit) then return end
    if Blocked(token, key, GetTime()) then return end
    local answers = ns.Answers(token, ns.Mood(key, sender))
    if #answers == 0 then return end
    local answer, first = Pick(answers), FirstName(sender)
    Answer(key, first, answer, format("You %s %s (%s).", Label(answer), first,
        format(ns.events[token].echo, quest)), true)
end

---------------------------------------------------------------------------
-- Duels. The server tells everyone nearby how a duel ended ("Bob has defeated Ann in a duel", "Ann has fled
-- from Bob in a duel"), so EzReflex reads that system line in the game's own words (any client language):
-- your own duels get an answer aimed at your foe, ones you watch a cheer for the winner.
---------------------------------------------------------------------------
-- "%1$s has defeated %2$s" -> anchored pattern and which argument each capture is (as EzChronicle's).
function ns.FormatPattern(fmt)
    if type(fmt) ~= "string" then return end
    local order, auto = {}, 0
    local p = fmt:gsub("%%(%d?)%$?([sd])", function(i, c)
        if i ~= "" then
            order[#order + 1] = tonumber(i)
        else
            auto = auto + 1
            order[#order + 1] = auto
        end
        return c == "d" and "\002" or "\001"
    end)
    p = p:gsub("[%^%$%(%)%.%[%]%*%+%-%?]", "%%%0"):gsub("\001", "(.+)"):gsub("\002", "(%%d+)")
    return { pat = "^" .. p .. "$", order = order }
end

-- The format's arguments in their own order, or nil when msg isn't it.
local function Match(f, msg)
    if not f then return end
    local caps = { msg:match(f.pat) }
    if #caps == 0 then return end
    local args = {}
    for i, n in ipairs(f.order) do args[n] = caps[i] end
    return args
end

-- Both strings put the winner first and the loser second.
local DUEL_KNOCKOUT = ns.FormatPattern(DUEL_WINNER_KNOCKOUT)
local DUEL_RETREAT = ns.FormatPattern(DUEL_WINNER_RETREAT)

-- Winner, loser and whether the loser fled, from a system line; nil when it isn't a duel's end.
function ns.DuelResult(msg)
    local a = Match(DUEL_KNOCKOUT, msg)
    local fled = not a and Match(DUEL_RETREAT, msg)
    a = a or fled
    if a and a[1] and a[2] then return a[1], a[2], fled and true or false end
end

-- A unit EzReflex can measure this person's distance on, or nil (strangers usually have none).
local function SeenUnit(key)
    if PlayerUnit("target") == key then return "target" end
    if PlayerUnit("mouseover") == key then return "mouseover" end
    return GroupUnit(key)
end

-- Whom to answer, with what, and why (for the echo), for a duel's end; nil when there's nothing to say.
local function DuelAnswer(winner, loser, fled)
    local me, wKey, lKey = MyKey(), ns.Key(winner), ns.Key(loser)
    local wFirst, lFirst = FirstName(winner), FirstName(loser)
    if wKey == me then
        local token = fled and ns.DUELFLED or ns.DUELWON
        return token, lKey, lFirst, ns.Answers(token, ns.Mood(lKey, loser)),
            fled and "they fled from your duel" or "you beat them in a duel"
    elseif lKey == me then
        if fled then return end -- you ran: nothing to say
        return ns.DUELLOST, wKey, wFirst, ns.Answers(ns.DUELLOST, ns.Mood(wKey, winner)), "they beat you in a duel"
    end
    -- Watched. The line reaches everyone around; a duelist EzReflex can measure must be in sight and ~28 yd too.
    for _, key in ipairs({ wKey, lKey }) do
        local unit = SeenUnit(key)
        if unit and not Near(unit) then return end
    end
    local wMood = ns.Mood(wKey, winner)
    if ns.Mood(lKey, loser) == "warm" and wMood ~= "warm" then
        return ns.DUELWATCH, lKey, lFirst, Known(ns.DUEL_CONSOLE),
            format(fled and "they fled from a duel with %s" or "they lost a duel to %s", wFirst)
    end
    return ns.DUELWATCH, wKey, wFirst, ns.Answers(ns.DUELWATCH, wMood),
        format(fled and "%s fled from their duel" or "they beat %s in a duel", lFirst)
end

local function OnSystem(msg)
    if issecret(msg) or type(msg) ~= "string" then return end
    local winner, loser, fled = ns.DuelResult(msg)
    if not winner then return end
    local token, key, first, answers, why = DuelAnswer(winner, loser, fled)
    if not token or #answers == 0 or Blocked(token, key, GetTime()) then return end
    local answer = Pick(answers)
    Answer(key, first, answer, format("You %s %s (%s).", Label(answer), first, why), true)
end

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
local function Help()
    Print(format("%s, answering %d%% of emotes. Commands:", EzReflexDB.enabled and "On" or "Off", EzReflexDB.chance))
    Print("/reflex on|off - answer emotes or not;  /reflex toggle - flip it (or bind a key: Key Bindings > AddOns > EzReflex)")
    Print("/reflex chance <0-100> - how often you answer")
    Print("/reflex cd <sec> - between any two answers;  cd person <sec>;  cd pingpong <sec>")
    Print("/reflex list - what you answer to what")
    Print("/reflex set <emote> <answer1,answer2...>|default|none - this character's answers (set cold ... for rivals)")
    Print("/reflex toggle <emote> - switch answering one emote on or off (also levelup, death, buffed; duels: won, lost, fled, watch; Questie's objective, item, quest, abandon, accept)")
    Print("/reflex buffs - buffs you never thank (Battle Shout...);  buffs skip <buff>;  buffs allow <buff>|all")
    Print("/reflex reset - drop this character's own answers")
    Print("/reflex test <emote or emote line> [name] - what you'd do, sends nothing")
    Print("/reflex trp [on|off] - Total RP 3 relations and what each means;  trp <relation> warm|cold|none|default")
    Print("/reflex quiet - hide or show the (Reflex) chat echo;  /reflex config - options")
end

local function List()
    Print("Incoming -> answers (repeats weigh more):")
    local function Line(token)
        local answers, from = ns.Answers(token)
        local line = format("%s -> %s", Label(token), #answers > 0 and Labels(answers) or "nothing")
        if from == "yours" then line = line .. " |cff7fd4ff(yours)|r" end
        if EzReflexDB.emotes[token] == false then line = "|cff808080" .. line .. " (off)|r" end
        if ns.WARM[token] and from ~= "yours" then line = line .. " |cff9d9d9dfriends: " .. Labels(Known(ns.WARM[token])) .. "|r" end
        Print(line)
    end
    for _, token in ipairs(ns.incoming) do Line(token) end
    for _, event in ipairs(ns.EVENTS) do Line(event.token) end
    Print("Rivals and enemies (EzAcquaintances, Total RP 3): " .. Labels(Known(EzReflexCharDB.cold or ns.COLD)))
end
ns.List = List

local function ParseList(arg)
    local list, bad = {}, {}
    for word in arg:gmatch("[^,%s]+") do
        local token = ns.FindToken(word)
        if token then list[#list + 1] = token else bad[#bad + 1] = word end
    end
    return list, bad
end

local function Set(rest)
    local what, arg = rest:match("^(%S+)%s*(.*)$")
    if not what then return Print("Usage: /reflex set <emote> <answer1,answer2...>|default|none") end
    arg = Trim(arg):lower()
    local cold = what:lower() == "cold"
    local token = not cold and FindIncoming(what)
    if not cold and not token then return Print("No emote called " .. what .. ".") end
    if token and not ns.isIncoming[token] then
        return Print("EzReflex can't tell when someone does " .. Label(token) .. " at you, so it has nothing to answer.")
    end
    local function Store(v)
        if cold then EzReflexCharDB.cold = v else EzReflexCharDB.reactions[token] = v end
    end
    local name = cold and "rivals" or Label(token)
    if arg == "" then
        local answers, from = ns.Answers(token, cold and "cold" or nil)
        return Print(format("%s -> %s (%s).", name, Labels(answers), from))
    elseif arg == "default" then
        Store(nil)
        return Print(name .. " is back to the default answers.")
    elseif arg == "none" then
        Store({})
        return Print("This character won't answer " .. name .. ".")
    end
    local list, bad = ParseList(arg)
    if #bad > 0 then return Print("Unknown emote(s): " .. table.concat(bad, ", ") .. ". Nothing changed.") end
    Store(list)
    Print(format("%s -> %s (this character).", name, Labels(list)))
end

local function Test(rest)
    rest = Trim(rest)
    if rest == "" then return Print("Usage: /reflex test <emote or a line like \"Bob bows before you.\"> [name]") end
    local first, name = rest:match("^(%S+)%s*(.-)$") -- name may be "First Surname"
    local token = first and FindIncoming(first)
    local sender
    if token then
        sender = name ~= "" and name or nil
    else
        token = ns.QuestieKind(rest) -- a Questie line ("{rt1} Questie: Quest Completed: [Name]") names nobody
        if not token then
            sender = rest:match("^(%S+)")
            token = ns.Identify(rest, sender)
        end
        if not token then return Print("Not an emote aimed at you or a Questie line that EzReflex knows: \"" .. rest .. "\"") end
    end
    local key = sender and ns.Key(sender)
    local mood, why = nil, nil
    if key then mood, why = ns.Mood(key, sender) end
    local answers, from = ns.Answers(token, mood)
    local event = ns.events[token]
    Print(format("%s -> %s (%s)%s.", event and event.what or Label(token) .. " at you",
        #answers > 0 and Labels(answers) or "nothing", from, mood and format(", %s is %s: %s", sender, mood, why) or ""))
    local reason = Blocked(token, key, GetTime())
    if #answers == 0 then
        Print("You wouldn't answer it.")
    elseif reason then
        Print("Right now you wouldn't answer: " .. reason .. ".")
    else
        local busy = event and StateBlocked(true) -- group events wait out moving, and always get an answer
        Print(format("Right now you'd answer %s %s%s. Nothing sent.", Label(Pick(answers)),
            busy and format("once you're free (%s; waits up to %ds)", busy, ns.EVENT_WAIT) or "after a short pause",
            event and "" or format(" (%d%% chance)", EzReflexDB.chance)))
    end
end

local function Cooldown(rest)
    local which, n = rest:lower():match("^(%a*)%s*(%d*%.?%d+)$")
    local field = ({ [""] = "cooldown", person = "personCooldown", pingpong = "pingPong" })[which or "x"]
    if not field then
        return Print(format("Cooldowns: %ds between answers, %ds per person, %ds ping-pong guard. " ..
            "Change with /reflex cd <sec>, cd person <sec>, cd pingpong <sec>.",
            EzReflexDB.cooldown, EzReflexDB.personCooldown, EzReflexDB.pingPong))
    end
    EzReflexDB[field] = math.min(600, tonumber(n))
    Print(format("%s set to %ds.", ({ cooldown = "Cooldown", personCooldown = "Per-person cooldown",
        pingPong = "Ping-pong guard" })[field], EzReflexDB[field]))
end

-- The master switch: off holds back every answer, group events too, and drops one already waiting on its timer
-- (Answer rechecks StateBlocked when it fires). Through the options setting when it's built, so an open options
-- page shows the change.
function ns.SetEnabled(on)
    if ns.enabledSetting then ns.enabledSetting:SetValue(on) else EzReflexDB.enabled = on end
    if on then
        Print("|cff40ff40On|r: you answer emotes aimed at you again.")
    else
        Print("|cffff4040Off|r: no answers at all until you turn it back on (same key, /reflex toggle or /reflex on).")
    end
end

local function Toggle()
    ns.SetEnabled(not EzReflexDB.enabled)
end

local MOOD_TEXT = { warm = "|cff40ff40warm|r", cold = "|cff6fa8ffcold|r", none = "normal answers" }

-- /reflex trp: list TRP3's relations and what each means here; /reflex trp <relation> warm|cold|none|default.
local function Trp(rest)
    local list = Trp3Relations()
    if not list then return Print("Total RP 3 isn't loaded (or not ready yet).") end
    rest = Trim(rest)
    if rest == "" then
        Print(format("Total RP 3 relations (%s):", EzReflexDB.trp and "on" or "|cffff4040off|r, /reflex trp on"))
        for _, info in ipairs(list) do
            local mood, own = ns.Trp3MoodOf(info)
            Print(format("  %s -> %s%s", Trp3Label(info), MOOD_TEXT[mood], own and " |cff7fd4ff(yours)|r" or ""))
        end
        return Print("Change one with /reflex trp <relation> warm|cold|none|default.")
    end
    local lower = rest:lower()
    if lower == "on" or lower == "off" then
        EzReflexDB.trp = lower == "on"
        if ns.trpSetting then ns.trpSetting:SetValue(EzReflexDB.trp) end
        return Print("Total RP 3 relations " .. (EzReflexDB.trp and "on." or "off."))
    end
    local what, mood = lower:match("^(.-)%s+(%a+)$")
    if not (mood == "warm" or mood == "cold" or mood == "none" or mood == "default") then
        return Print("Usage: /reflex trp <relation> warm|cold|none|default")
    end
    for _, info in ipairs(list) do
        if Trp3Label(info):lower() == what or info.id:lower() == what then
            EzReflexDB.trpMoods = EzReflexDB.trpMoods or {}
            EzReflexDB.trpMoods[info.id] = mood ~= "default" and mood or nil
            return Print(format("%s -> %s.", Trp3Label(info), MOOD_TEXT[(ns.Trp3MoodOf(info))]))
        end
    end
    Print("No Total RP 3 relation called \"" .. what .. "\". /reflex trp lists them.")
end
ns.Trp = Trp

-- Key Bindings > AddOns > EzReflex (Bindings.xml).
function EzReflex_Toggle()
    if EzReflexDB then Toggle() end
end

-- Forever's addon drawer (named in the TOC; Classic Era has no drawer). Left = on/off, right = options.
function EzReflex_OnAddonCompartmentClick(_, which)
    if not EzReflexDB then return end
    if which == "RightButton" then
        if ns.settingsCategory then Settings.OpenToCategory(ns.settingsCategory:GetID()) end
    else
        Toggle()
    end
end

function EzReflex_OnAddonCompartmentEnter(_, menuButton)
    if not EzReflexDB then return end
    GameTooltip:SetOwner(menuButton, "ANCHOR_LEFT")
    GameTooltip:AddLine("EzReflex")
    GameTooltip:AddLine(EzReflexDB.enabled and "|cff40ff40Answering emotes|r" or "|cffff4040Off: not answering|r")
    GameTooltip:AddLine("Click: turn on or off", 1, 1, 1)
    GameTooltip:AddLine("Right-click: options", 1, 1, 1)
    GameTooltip:Show()
end

function EzReflex_OnAddonCompartmentLeave()
    GameTooltip:Hide()
end

local COMMANDS = {
    on = function() ns.SetEnabled(true) end,
    off = function() ns.SetEnabled(false) end,
    chance = function(rest)
        local n = tonumber(rest)
        if not n then return Print(format("You answer %d%% of emotes. Change with /reflex chance <0-100>.", EzReflexDB.chance)) end
        EzReflexDB.chance = math.max(0, math.min(100, math.floor(n + 0.5)))
        Print(format("You answer %d%% of emotes.", EzReflexDB.chance))
    end,
    cd = Cooldown,
    list = List,
    set = Set,
    toggle = function(rest)
        rest = Trim(rest)
        if rest == "" then return Toggle() end
        local token = FindIncoming(rest)
        if not token then return Print("No emote called " .. rest .. ". /reflex toggle alone turns EzReflex on or off.") end
        EzReflexDB.emotes[token] = EzReflexDB.emotes[token] == false
        Print(format("Answers to %s: %s.", Label(token), EzReflexDB.emotes[token] and "on" or "off"))
    end,
    reset = function()
        wipe(EzReflexCharDB.reactions)
        EzReflexCharDB.cold = nil
        Print("This character's own answers are gone; back to the defaults.")
    end,
    test = Test,
    trp = Trp,
    buffs = Buffs,
    quiet = function()
        EzReflexDB.echo = not EzReflexDB.echo
        Print("Chat echo " .. (EzReflexDB.echo and "on." or "off."))
    end,
    config = function()
        if ns.settingsCategory then Settings.OpenToCategory(ns.settingsCategory:GetID()) end
    end,
}

SLASH_EZREFLEX1 = "/reflex"
SLASH_EZREFLEX2 = "/ezreflex"
SlashCmdList.EZREFLEX = function(msg)
    msg = Trim(msg)
    local cmd, rest = msg:match("^(%S+)%s*(.*)$")
    local fn = cmd and COMMANDS[cmd:lower()]
    if fn then return fn(rest) end
    Help()
end

---------------------------------------------------------------------------
-- Init
---------------------------------------------------------------------------
local questieChat = {}
for _, event in ipairs(ns.QUESTIE_CHANNELS) do questieChat[event] = true end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function(self, event, ...)
    if event == "CHAT_MSG_TEXT_EMOTE" then
        local text, sender, _, _, _, _, _, _, _, _, _, guid = ...
        return OnTextEmote(text, sender, guid)
    elseif questieChat[event] then
        return OnQuestie(...)
    elseif event == "CHAT_MSG_SYSTEM" then
        return OnSystem(...)
    elseif event == "UNIT_AURA" then
        return OnAura(...)
    elseif event == "COMBAT_LOG_EVENT_UNFILTERED" then
        return OnCombatLog()
    elseif event == "UNIT_LEVEL" then
        return OnUnitLevel(...)
    elseif event == "UNIT_HEALTH" or event == "UNIT_FLAGS" then
        return OnUnitHealth(...)
    elseif event == "PLAYER_TARGET_CHANGED" then
        return Remember("target")
    elseif event == "GROUP_ROSTER_UPDATE" or event == "PLAYER_ENTERING_WORLD" then
        ForGroup(Remember)
        return ForGroup(RememberDeath)
    end
    EzReflexDB = EzReflexDB or {}
    EzReflexCharDB = EzReflexCharDB or {}
    for k, v in pairs(ns.DEFAULTS) do
        if EzReflexDB[k] == nil then EzReflexDB[k] = v end
    end
    EzReflexDB.emotes = EzReflexDB.emotes or {}
    EzReflexCharDB.reactions = EzReflexCharDB.reactions or {}
    SeedSkips()
    BuildCatalog()
    Compile()
    for token in pairs(ns.isIncoming) do
        if EzReflexDB.emotes[token] == nil then EzReflexDB.emotes[token] = true end
    end
    ns.BuildSettings()
    -- Level-ups, deaths and duels don't depend on the client's language, and Questie's lines on the sender's, not yours.
    self:RegisterEvent("CHAT_MSG_SYSTEM")
    self:RegisterEvent("UNIT_LEVEL")
    self:RegisterUnitEvent("UNIT_AURA", "player")
    if ns.ERA then self:RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED") end
    self:RegisterEvent("UNIT_HEALTH")
    self:RegisterEvent("UNIT_FLAGS")
    self:RegisterEvent("PLAYER_TARGET_CHANGED")
    self:RegisterEvent("GROUP_ROSTER_UPDATE")
    self:RegisterEvent("PLAYER_ENTERING_WORLD")
    for chat in pairs(questieChat) do pcall(self.RegisterEvent, self, chat) end
    if ns.LOCALES[GetLocale()] then
        self:RegisterEvent("CHAT_MSG_TEXT_EMOTE")
    else
        Print("only knows English emote lines for now, so it only answers level-ups, deaths, duels and Questie lines on this client.")
    end
end)
