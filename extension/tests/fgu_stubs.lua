--
-- Minimal stand-ins for the Fantasy Grounds APIs TableLink uses, so its logic
-- can be tested outside FGU (see test_extension.py). Includes a small
-- in-memory database with wildcard handlers.
--
-- Returns a function(encodeJSON, decodeJSON) that builds a fresh environment.
--

return function(encodeJSON, decodeJSON)
	local E = setmetatable({}, { __index = _G });
	local T = {
		files = {},          -- path -> text written with File.saveTextFile
		inbox = nil,
		console = {},
		system = {},
		chat = {},           -- Comm.deliverChatMessage
		rolls = {},          -- { rSource, vTargets, rRoll } passed to the original ActionsManager.roll
		targeting = {},      -- actionDirect calls: { sDragType, vPreTargeted }
		messages = {},       -- createActionMessage results
		ctTargets = {},      -- ct path -> list of target paths
		receive = {},        -- ChatManager receive callbacks
		manual = {},         -- manual roll entries
		ruleset = "5E",
		oob = {},            -- OOB type -> handler (OOBManager)
		oobSent = {},        -- { msg, user } passed to Comm.deliverOOBMessage
		users = {},          -- User.getActiveUsers
		time = nil,          -- set to fix os.time()
	};
	E.T = T;
	E.os = setmetatable({
		time = function(...)
			if T.time and select("#", ...) == 0 then return T.time; end
			return os.time(...);
		end,
	}, { __index = os });
	E.OOBManager = { registerOOBMsgHandler = function(sType, fn) T.oob[sType] = fn; end };
	E.User = { getActiveUsers = function() return T.users; end };

	-- Database -----------------------------------------------------------------

	local root = { name = "", children = {}, type = "node" };
	local handlers = {};   -- { pattern, event, fn }

	local function pathOf(n)
		local t = {};
		while n and n ~= root do
			table.insert(t, 1, n.name);
			n = n.parent;
		end
		return table.concat(t, ".");
	end

	local function toPattern(s)
		return "^" .. s:gsub("%.", "%%."):gsub("%*", "[^%%.]+") .. "$";
	end

	local function fire(sEvent, node, ...)
		local sPath = pathOf(node);
		for _, h in ipairs(handlers) do
			if h.event == sEvent and sPath:match(h.pattern) then
				h.fn(node, ...);
			end
		end
	end

	local function findExact(sPath)
		local n = root;
		for part in sPath:gmatch("[^%.]+") do
			n = n.children[part];
			if not n then return nil; end
		end
		return n;
	end

	-- Module records are stored as "type.id-1@Module" here; FGU writes a node
	-- inside one as "type.id-1.sub.id-2@Module", so move the suffix to find it.
	local function find(sPath)
		if type(sPath) == "table" then return sPath; end
		if sPath == nil or sPath == "" then return nil; end
		local n = findExact(sPath);
		if n then return n; end
		local sBase, sModule = sPath:match("^([^@]+)(@[^%.]+)$");
		if not sBase then return nil; end
		local tParts = {};
		for part in sBase:gmatch("[^%.]+") do table.insert(tParts, part); end
		for i = 2, #tParts - 1 do
			local tTry = {};
			for j, part in ipairs(tParts) do
				table.insert(tTry, (j == i) and (part .. sModule) or part);
			end
			n = findExact(table.concat(tTry, "."));
			if n then return n; end
		end
		return nil;
	end

	local function create(sPath, sType)
		local n = root;
		for part in sPath:gmatch("[^%.]+") do
			local c = n.children[part];
			if not c then
				c = { name = part, parent = n, children = {}, type = "node" };
				n.children[part] = c;
				if n.type == "node" then fire("onChildAdded", n, c); end
			end
			n = c;
		end
		if sType then n.type = sType; end
		return n;
	end

	local function fireUpdateChain(n)
		while n and n ~= root do
			fire("onUpdate", n);
			n = n.parent;
		end
	end

	E.DB = {
		addHandler = function(sPath, sEvent, fn)
			table.insert(handlers, { pattern = toPattern(sPath), event = sEvent, fn = fn });
		end,
		findNode = function(s) return find(s); end,
		getType = function(v)
			local n = find(v);
			return n and n.type or nil;
		end,
		getValue = function(v, sub, default)
			if sub ~= nil and type(sub) ~= "string" then
				default, sub = sub, nil; -- DB.getValue(path, default)
			end
			local n = find(v);
			if n and sub then n = find(pathOf(n) .. "." .. sub); end
			if not n or n.type == "node" then return default; end
			if n.type == "windowreference" then return n.value[1], n.value[2]; end
			return n.value;
		end,
		setValue = function(v, sType, value, value4)
			local sPath = type(v) == "table" and pathOf(v) or v;
			if value4 ~= nil then
				-- DB.setValue(node, subpath, type, value)
				sPath = sPath .. "." .. sType;
				sType, value = value, value4;
			end
			local n = create(sPath, sType);
			n.value = value;
			fireUpdateChain(n);
			return n;
		end,
		createNode = function(sPath) return create(sPath); end,
		deleteNode = function(v)
			local n = find(v);
			if not n then return; end
			fire("onDelete", n);
			n.parent.children[n.name] = nil;
		end,
		getChildren = function(v)
			local n = find(v);
			local t = {};
			if n then for k, c in pairs(n.children) do t[k] = c; end end
			return t;
		end,
		getChildList = function(v, sub)
			local n = find(v);
			if n and sub then n = find(pathOf(n) .. "." .. sub); end
			local t = {};
			if n then for _, c in pairs(n.children) do table.insert(t, c); end end
			return t;
		end,
		getPath = function(v, sub)
			local s = type(v) == "table" and pathOf(v) or v;
			if sub then s = s .. "." .. sub; end
			return s;
		end,
		getName = function(v) local n = find(v); return n and n.name; end,
		getParent = function(v) local n = find(v); return n and n.parent ~= root and n.parent or nil; end,
		-- Module records are named "id-1@Module" in this stub.
		getModule = function(v)
			local n = find(v);
			return n and (pathOf(n):match("@([^%.]+)") or "") or "";
		end,
		isPublic = function(v) local n = find(v); return n ~= nil and n.public == true; end,
		setPublic = function(v, b) local n = find(v); if n then n.public = b; end end,
		getChildrenGlobal = function(v)
			local n = find(v);
			local t = {};
			if n then for _, c in pairs(n.children) do table.insert(t, c); end end
			table.sort(t, function(x, y) return x.name < y.name; end);
			return t;
		end,
		-- getChild(node, "...") style: n dots go up n-1 levels; otherwise a child path.
		getChild = function(v, sub)
			local n = find(v);
			if not n then return nil; end
			local dots = sub:match("^(%.+)$");
			if dots then
				for _ = 2, #dots do n = n and n.parent; end
				return n;
			end
			return find(pathOf(n) .. "." .. sub);
		end,
	};

	-- Core services -------------------------------------------------------------

	E.Session = { IsHost = true, UserName = "gm" };
	E.Debug = { console = function(s) table.insert(T.console, s); end };
	E.Comm = {
		registerSlashHandler = function() end,
		deliverOOBMessage = function(msg, sUser) table.insert(T.oobSent, { msg = msg, user = sUser }); end,
		deliverChatMessage = function(msg)
			table.insert(T.chat, msg);
			local copy = {};
			for k, v in pairs(msg) do copy[k] = v; end
			if T.stripDice and copy.dice then copy.dice = nil; copy.diemodifier = nil; copy.hasdice = true; end
			for _, fn in ipairs(T.receive) do fn(copy); end
		end,
	};
	E.Input = {
		addEventHandler = function() end,
		isShiftPressed = function() return T.shift == true; end,
		isControlPressed = function() return T.control == true; end,
		isAltPressed = function() return false; end,
	};
	E.Utility = { encodeJSON = encodeJSON, decodeJSON = decodeJSON };
	E.StringManager = { trim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")); end };
	E.ChatManager = {
		SystemMessage = function(s) table.insert(T.system, s); end,
		registerReceiveMessageCallback = function(fn) table.insert(T.receive, fn); end,
		createBaseMessage = function(rActor) return { sender = rActor.sName, assets = { "portrait" } }; end,
	};
	E.Interface = {
		getRuleset = function() return T.ruleset; end,
		findWindow = function(sClass)
			if sClass == "manualrolls" and T.manualMain then return T.manualMain; end
			return nil;
		end,
	};
	E.File = {
		getDataFolder = function() return "C:/FG/"; end,
		openTextFile = function(p)
			if p:find("TableLink_inbox.json", 1, true) then return T.inbox; end
			return T.files[p];
		end,
		saveTextFile = function(p, s) T.files[p] = s; end,
	};

	-- Actors ---------------------------------------------------------------------

	local function resolveActor(v)
		local s = type(v) == "table" and pathOf(v) or v;
		local n = find(s);
		if not n then return nil; end
		local r = { sCreatureNode = s, sName = E.DB.getValue(s .. ".name") or s };
		-- PCs point at their CT entry through ct.link stub data
		for _, ct in pairs(E.DB.getChildren("combattracker.list")) do
			local _, rec = E.DB.getValue(pathOf(ct) .. ".link");
			if rec == s or pathOf(ct) == s then r.sCTNode = pathOf(ct); end
		end
		return r;
	end
	E.ActorManager = {
		resolveActor = resolveActor,
		getCreatureNodeName = function(r) return r and r.sCreatureNode or ""; end,
		getCreatureNode = function(r) return find(r.sCreatureNode); end,
		getCTNode = function(r) return r.sCTNode and find(r.sCTNode) or nil; end,
		getDisplayName = function(r) return r.sName; end,
		isPC = function(r) return r ~= nil and (r.sCreatureNode or ""):sub(1, 10) == "charsheet."; end,
	};
	E.TargetingManager = {
		getFullTargets = function(rActor)
			local t = {};
			for _, s in ipairs(T.ctTargets[rActor and rActor.sCTNode or ""] or {}) do
				table.insert(t, resolveActor(s));
			end
			return t;
		end,
		clearCTTargets = function(nodeCT) T.ctTargets[pathOf(nodeCT)] = {}; end,
		addCTTarget = function(nodeCT, nodeTarget)
			local s = pathOf(nodeCT);
			T.ctTargets[s] = T.ctTargets[s] or {};
			table.insert(T.ctTargets[s], pathOf(nodeTarget));
		end,
	};
	E.GameManager = {
		getActionProperty = function(sType, sProp)
			if sProp == "sTargeting" and (sType == "attack" or sType == "damage" or sType == "powersave") then
				return (sType == "damage") and "all" or "each";
			end
			return nil;
		end,
	};

	-- Actions: a tiny version of CoreRPG's pipeline ----------------------------------

	E.ActionsManager = {};
	local AM = E.ActionsManager;
	function AM.actionDirect(rActor, sDragType, rRolls, vPreTargeted)
		table.insert(T.targeting, { sDragType = sDragType, vPreTargeted = vPreTargeted });
		local tGroups = vPreTargeted or { {} };
		for _, tGroup in ipairs(tGroups) do
			for _, rRoll in ipairs(rRolls) do
				AM.roll(rActor, tGroup, rRoll, true);
			end
		end
	end
	function AM.performMultiAction(_, rActor, sType, rRolls) AM.actionDirect(rActor, sType, rRolls); end
	function AM.performAction(_, rActor, rRoll) AM.performMultiAction(nil, rActor, rRoll.sType, { rRoll }); end
	function AM.roll(rSource, vTargets, rRoll)
		table.insert(T.rolls, { rSource = rSource, vTargets = vTargets, rRoll = rRoll });
		AM.resolveAction(rSource, vTargets, rRoll);
	end
	-- The dice landed. Rulesets with their own chat cards (SWADE) set
	-- T.resultHandler: it builds and delivers the message itself.
	function AM.resolveAction(rSource, rTarget, rRoll)
		if T.resultHandler then
			T.resultHandler(rSource, rTarget, rRoll);
			return;
		end
		local msg = AM.createActionMessage(rSource, rRoll);
		table.insert(T.messages, msg);
	end
	function AM.createActionMessage(rSource, rRoll)
		return { sender = rSource and rSource.sName or "GM", text = rRoll.sDesc, secret = T.hideGMRolls or false };
	end

	E.PowerActionManagerCore = {
		getActionText = function(nodeAction)
			local t = E.DB.getValue(nodeAction, "type", "");
			if t == "heal" then return "1d8+3"; end
			if t == "cast" then return ""; end
			return t;
		end,
	};
	E.CharWeaponManager = {
		getAttackBonus = function() return 5, "dexterity"; end,
		buildDamageString = function() return "1d8+3 piercing\n1d6 fire"; end,
		buildAttackAction = function(rActor, nodeWeapon)
			return { label = E.DB.getValue(nodeWeapon, "name", ""), modifier = 5, range = E.DB.getValue(nodeWeapon, "type", 0) == 1 and "R" or "M" };
		end,
		buildDamageAction = function(_, nodeWeapon) return { label = E.DB.getValue(nodeWeapon, "name", "") }; end,
		decrementAmmo = function(_, nodeWeapon)
			E.DB.setValue(pathOf(nodeWeapon) .. ".ammo", "number", (E.DB.getValue(nodeWeapon, "ammo", 0)) + 1);
		end,
	};
	E.ActionAttack = {
		performRoll = function(_, rActor, rAction)
			local r = { sType = "attack", sDesc = "[ATTACK] " .. rAction.label, aDice = { { type = "d20" } }, nMod = rAction.modifier };
			if E.ModifierManager.getKey("ADV") then r.bADV = true; table.insert(r.aDice, { type = "d20" }); end
			if E.ModifierManager.getKey("PLUS2") then r.nMod = r.nMod + 2; end
			AM.performMultiAction(nil, rActor, "attack", { r });
		end,
	};
	E.ActionDamageD20 = {
		performRoll = function(_, rActor, rAction)
			AM.performMultiAction(nil, rActor, "damage", { { sType = "damage", sDesc = "[DAMAGE] " .. rAction.label, aDice = { { type = "d8" } }, nMod = 0 } });
		end,
	};
	E.ActionSkill = {
		performRoll = function(_, rActor, nodeSkill)
			AM.performAction(nil, rActor, { sType = "skill", sDesc = "[SKILL] " .. E.DB.getValue(nodeSkill, "name", ""), aDice = { { type = "d20" } }, nMod = 0 });
		end,
	};
	E.ActionSave = {
		performRoll = function(_, rActor, sSave)
			AM.performAction(nil, rActor, { sType = "save", sDesc = "[SAVE] " .. sSave, aDice = { { type = "d20" } }, nMod = 0 });
		end,
	};
	E.DiceManager = {
		convertStringToDice = function(s)
			local n, d, m = s:match("^(%d*)d(%d+)%+?(%-?%d*)$");
			if not d then return {}, 0; end
			local t = {};
			for _ = 1, tonumber(n ~= "" and n or "1") do table.insert(t, { type = "d" .. d }); end
			return t, tonumber(m) or 0;
		end,
		convertDiceToString = function(aDice, nMod)
			local t = {};
			for _, v in ipairs(aDice) do table.insert(t, type(v) == "table" and v.type or v); end
			return table.concat(t, "+") .. ((nMod or 0) ~= 0 and ("+" .. nMod) or "");
		end,
	};

	-- Desktop modifier keys: reading a key clears it, like FGU.
	T.keys = {};
	E.ModifierManager = {
		setKey = function(k, b) T.keys[k] = b or nil; end,
		getRawKey = function(k) return T.keys[k]; end,
		getKey = function(k) local b = T.keys[k]; T.keys[k] = nil; return b; end,
	};
	E.OptionsManager = { isOption = function(k, v) return (T.options or {})[k] == v; end };
	E.StringManager.trim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")); end;
	E.StringManager.capitalize = function(s) return (s:gsub("^%l", string.upper)); end;

	-- 5E spells: a queue of rolls, the first now and the rest "later" (T.queue),
	-- targets read from TargetingManager.getFullTargets like the real code.
	E.PowerManager5E = {
		resetPower = function(_, nodePower) E.DB.setValue(pathOf(nodePower) .. ".upcast", "number", 0); end,
		setSpellUpcast = function(nodePower, n) E.DB.setValue(pathOf(nodePower) .. ".upcast", "number", n); end,
		buildPerformPowerData = function(rActor, nodePower)
			if E.DB.getValue(nodePower, "legacy", 0) == 1 then
				return nil; -- older action format: no cast sequence
			end
			return { nodePower = nodePower, nPowerLevel = E.DB.getValue(nodePower, "level", 0),
				tTargets = E.TargetingManager.getFullTargets(rActor) };
		end,
		performPowerInternal = function(rActor, tPowerData)
			T.cast = { level = tPowerData.nPowerLevel + E.DB.getValue(tPowerData.nodePower, "upcast", 0),
				bSlotSelected = tPowerData.bSlotSelected, nTargets = #tPowerData.tTargets };
			local sName = E.DB.getValue(tPowerData.nodePower, "name", "");
			AM.roll(rActor, tPowerData.tTargets, { sType = "attack", sDesc = "[ATTACK] " .. sName, aDice = { { type = "d20" } }, nMod = 0 }, true);
			T.queue = function()
				AM.roll(rActor, tPowerData.tTargets, { sType = "damage", sDesc = "[DAMAGE] " .. sName, aDice = { { type = "d8" } }, nMod = 0 }, true);
			end;
		end,
	};
	E.PowerManagerCore = {
		performDefaultPowerUse = function(nodePower) table.insert(T.chat, { sender = "power", text = E.DB.getValue(nodePower, "name", "") }); end,
	};
	E.PowerManager5E.consumeSpellSlot = function(rActor, n)
		local sPath = rActor.sCreatureNode .. ".powermeta.spellslots" .. n;
		local nMax, nUsed = E.DB.getValue(sPath .. ".max", 0), E.DB.getValue(sPath .. ".used", 0);
		if nUsed >= nMax then return false; end
		E.DB.setValue(sPath .. ".used", "number", nUsed + 1);
		return true;
	end;
	-- Sharing (CoreRPG): the window share button toggles sharing; pictures are sent.
	E.WindowManager = { getOuterWindowDatabaseNode = function(w) return w.node; end };
	E.WindowMenuManager = {
		performMenuShare = function(c)
			local n = c.window.node;
			E.DB.setPublic(n, not E.DB.isPublic(n));
		end,
	};
	E.PictureManager = { sendPictureShare = function(n) T.pictureShared = pathOf(n); end };
	E.Module = {
		getModuleInfo = function(s) return T.modules and T.modules[s] or nil; end,
	};
	E.LibraryData = {
		getMappings = function(s)
			local t = { item = { "item" }, spell = { "spell" }, class = { "class" }, npc = { "npc" },
				story = { "encounter" }, secret = { "secret" }, charsheet = { "charsheet" }, image = { "image" } };
			return t[s] or {};
		end,
		getRecordTypes = function()
			return { "charsheet", "class", "image", "item", "npc", "secret", "spell", "story" };
		end,
		isHidden = function(s) return s == "secret"; end,
	};
	E.PowerManager = {
		addPower = function(sClass, nodeSource, nodeChar, sGroup)
			T.addedPower = { class = sClass, source = pathOf(nodeSource), char = pathOf(nodeChar), group = sGroup };
		end,
		performPCPowerAction = function() end,
		evalAction = function(_, _, rAction) rAction.savemod = 13; end,
		getSaveActionData = function(nodeAction)
			local s = E.DB.getValue(nodeAction, "savetype", "");
			if s == "" then return nil; end
			return { type = "powersave", save = s };
		end,
		parseNPCPowerDesc = function(nodePower)
			local s = E.DB.getValue(nodePower, "desc", "");
			local a = s:find("+5 to hit", 1, true);
			if not a then return {}; end
			return { { type = "attack", startpos = a, endpos = a + 9, modifier = 5 } };
		end,
		-- The current 5E signature (rActor, nodePower, tAbility); tests can swap in the older one.
		convertParseAbilityToAction = function(_, nodePower, t)
			if not nodePower or type(t) ~= "table" then return nil; end
			return { type = t.type, modifier = t.modifier };
		end,
		performAction = function(_, rActor, rAction, nodePower)
			if rAction.type == "powersave" then
				AM.performMultiAction(nil, rActor, "powersave", { { sType = "powersave", sDesc = "[SAVE VS] " .. rAction.save, aDice = {}, nMod = 0 } });
				return;
			end
			AM.performAction(nil, rActor, { sType = "attack", sDesc = "[ATTACK] " .. E.DB.getValue(nodePower, "name", ""),
				aDice = { { type = "d20" } }, nMod = rAction.modifier });
		end,
	};
	E.ActionSkill.performNPCRoll = function(_, rActor, sSkill, nBonus)
		AM.performAction(nil, rActor, { sType = "skill", sDesc = "[SKILL] " .. sSkill, aDice = { { type = "d20" } }, nMod = nBonus });
	end;
	E.ItemManager = {
		getTargetInventoryListPath = function() return "inventorylist"; end,
		addItemToList = function(sList, sClass, nodeSource, bAll, nCount)
			T.transfer = { list = sList, class = sClass, source = pathOf(nodeSource), all = bAll, count = nCount };
		end,
	};

	-- Manual roll window -----------------------------------------------------------

	local function control(v)
		local c = { v = v };
		function c.getValue() return c.v; end
		function c.setValue(x) c.v = x; end
		return c;
	end
	E.ManualRollManager = {
		addRoll = function(rRoll, rSource, vTargets)
			if not T.manualMain then
				local main = { entries = {} };
				main.list = { getWindows = function()
					local t = {};
					for _, w in ipairs(main.entries) do table.insert(t, w); end
					return t;
				end };
				T.manualMain = main;
			end
			local main = T.manualMain;
			local w = { rRoll = rRoll, rSource = rSource, slots = {} };
			for i, d in ipairs(rRoll.aDice) do w.slots[i] = { sort = control(i), label = control(d.type), value = control(0) }; end
			w.list = { getWindows = function() return w.slots; end };
			local function close()
				for i, x in ipairs(main.entries) do if x == w then table.remove(main.entries, i); break; end end
				E.TableLinkRR.onEntryClosed(w);
			end
			function w.processRoll() w.rolled = true; table.insert(T.manual, w); close(); end
			function w.processOK() w.submitted = true; table.insert(T.manual, w); close(); end
			w.close = close;
			table.insert(main.entries, w);
		end,
	};

	return E;
end
