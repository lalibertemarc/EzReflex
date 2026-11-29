-- Options page: Esc > Options > AddOns > EzReflex. Built at login, once the saved variables exist.
local _, ns = ...

function ns.BuildSettings()
    local category, layout = Settings.RegisterVerticalLayoutCategory("EzReflex")
    ns.settingsCategory = category
    local db = EzReflexDB

    local function Header(text)
        layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(text))
    end

    local function Register(key, varType, name)
        return Settings.RegisterAddOnSetting(category, "EZREFLEX_" .. key:upper(), key, db, varType, name,
            ns.DEFAULTS[key])
    end

    local function Check(key, name, tooltip)
        return Settings.CreateCheckbox(category, Register(key, Settings.VarType.Boolean, name), tooltip)
    end

    local function Slider(key, name, tooltip, min, max, step, formatter)
        local options = Settings.CreateSliderOptions(min, max, step)
        options:SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right, formatter)
        return Settings.CreateSlider(category, Register(key, Settings.VarType.Number, name), options, tooltip)
    end

    local function Percent(value) return format("%d%%", value) end
    local function Seconds(value) return format("%ds", value) end

    Header("Answering")
    ns.enabledSetting = Register("enabled", Settings.VarType.Boolean, "Answer emotes")
    Settings.CreateCheckbox(category, ns.enabledSetting,
        "When a player does a text emote at you (/bow, /wave, /hug...), your character answers with one of its own. "
        .. "Off holds back every answer, group events and duels too. Flip it quickly in a scene with a key (below), /reflex toggle or a click in the addon drawer.")
    -- No inline binding rows or search tags: they taint the options search in Forever.
    layout:AddInitializer(CreateSettingsButtonInitializer("Quick on/off key", "Key Bindings",
        function() Settings.OpenToCategory(Settings.KEYBINDINGS_CATEGORY_ID, "EzReflex") end,
        "Bind a key to turn EzReflex on or off, in the EzReflex section of the Key Bindings page.", false))
    Slider("chance", "Chance", "How often you answer an emote aimed at you.", 0, 100, 5, Percent)
    Check("echo", "Chat echo", "Prints \"(Reflex) You /bow back at Bob.\" in your chat (only you see it), so you know it was EzReflex.")
    Check("acquaintances", "Friends and rivals (EzAcquaintances)",
        "With EzAcquaintances loaded, people in its Book tagged rival, enemy, suspicious or liar get a cold answer (/glare, /snub, /rude...), and friends, allies and family a warmer one.")
    ns.trpSetting = Register("trp", Settings.VarType.Boolean, "Friends and rivals (Total RP 3)")
    Settings.CreateCheckbox(category, ns.trpSetting,
        "With Total RP 3 loaded, the relation you set on someone's profile counts too: Unfriendly gets a cold answer, Friend, Love and Family a warmer one. "
        .. "Relations you made yourself are guessed from their name (\"Rival\" cold, \"Old friend\" warm). "
        .. "If EzAcquaintances and Total RP 3 disagree, cold wins.")
    layout:AddInitializer(CreateSettingsButtonInitializer("Total RP 3 relations", "List in chat", function() ns.Trp("") end,
        "Prints each of your Total RP 3 relations and what it means here. Change one with /reflex trp <relation> warm|cold|none|default.", false))

    Header("Your group and duels")
    for _, event in ipairs(ns.EVENTS) do
        local setting = Settings.RegisterAddOnSetting(category, "EZREFLEX_IN_" .. event.token, event.token, db.emotes,
            Settings.VarType.Boolean, event.title, true)
        Settings.CreateCheckbox(category, setting, event.tip .. " Answers in combat too; waits while you're moving. The chance setting doesn't apply.")
    end
    layout:AddInitializer(CreateSettingsButtonInitializer("Buffs you never thank", "List in chat", function() ns.Buffs("") end,
        "Prints the buffs you don't thank anyone for (Battle Shout to start with: warriors shout it in combat for everyone around). "
        .. "/reflex buffs skip <buff> adds one (alone: the last buff you thanked someone for, named in the chat echo), /reflex buffs allow <buff> takes one off.", false))

    Header("Holding back")
    Check("combat", "Not in combat", "Don't answer emotes while you're in combat. Level-ups, deaths, duels and Questie lines are answered in combat anyway.")
    Check("moving", "Not while moving", "Stay quiet while you move: most emotes don't play their animation on the run.")
    Slider("cooldown", "Cooldown", "Shortest time between any two answers.", 0, 60, 1, Seconds)
    Slider("personCooldown", "Per-person cooldown", "Shortest time before you answer the same person again.", 0, 300, 5, Seconds)
    Slider("pingPong", "Ping-pong guard",
        "Ignore someone's emote this soon after you emoted at them (by hand or by EzReflex), so two EzReflex users don't keep answering each other.",
        0, 60, 1, Seconds)

    Header("Emotes you answer")
    layout:AddInitializer(CreateSettingsButtonInitializer("Answers", "List in chat", function() ns.List() end,
        "Prints what this character answers to each emote. Change them with /reflex set <emote> <answer1,answer2...>.", false))
    for _, token in ipairs(ns.incoming) do
        local label = "/" .. (ns.emotes[token] or token:lower())
        local setting = Settings.RegisterAddOnSetting(category, "EZREFLEX_IN_" .. token, token, db.emotes,
            Settings.VarType.Boolean, label, true)
        Settings.CreateCheckbox(category, setting, "Answer when someone does " .. label .. " at you.")
    end

    Settings.RegisterAddOnCategory(category)
end
