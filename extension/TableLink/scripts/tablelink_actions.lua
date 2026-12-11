--
-- TableLinkActions: performs actions for player devices on the host.
--
-- A device asks for an action by kind ("attack", "skill", "cast"...) plus the
-- actor and the sheet node it came from. We call the ruleset's own perform
-- functions with no drag info, exactly what clicking the sheet button does, so
-- modifiers, effects, advantage, targets, damage and Requested Rolls all work
-- as usual.
--
-- Targets: a device can drop an action on one or more combat tracker entries.
-- While the action runs, those targets replace the actor's CT targets for
-- every targeting lookup (TargetingManager.getFullTargets, used by
-- ActionsManager and by 5E's spell action queue), and are also handed to
-- ActionsManager.actionDirect as pre-targeted groups. The actor's real CT
-- targets are left untouched.
--
-- Impersonation: the roll's source is the character, so chat shows the
-- character's name and portrait. We also tag the description with the device
-- name ("[via Ruven's tablet]") and keep the result visible to everyone even
-- when the host hides GM rolls. 5E runs spell actions as a queue (attack, then
-- damage after the result lands), so we remember the device per actor for a
-- short while and tag those follow-up rolls too.
--
-- Physical dice: a device can ask to enter its own dice results. Its rolls
-- then go to the manual roll window instead of the 3D dice, and TableLinkRR
-- forwards the entry to the device to fill in.
--

local _tCtx = nil;               -- { sActor, sDevice, tTargets, bManual } while performing a device action
local _tRecent = {};             -- actor path -> { sActor, sDevice, bManual, nTime }
local RECENT_SECONDS = 20;
local fOriginalActionDirect = nil;
local fOriginalRoll = nil;
local fOriginalCreateMessage = nil;
local fOriginalGetFullTargets = nil;
local fOriginalResolveAction = nil;
local fOriginalDeliverChat = nil;
local fOriginalSWThrow = nil;
local fOriginalSWRollMessage = nil;
local _tResolving = nil;         -- { rSource, rRoll } while a device roll's result is handled

-- Is fn available on a ruleset script? Undefined globals are just nil in Lua.
local function has(tScript, sFn)
	if tScript == nil then
		return false;
	end
	local bOK, v = pcall(function() return tScript[sFn]; end);
	return bOK and v ~= nil;
end

local _tKinds = {};              -- kind -> { fn = function(rActor, tCmd), supported = function() }

-- NPC record lists whose entries are parsed into rollable abilities (5E).
local NPC_POWER_LISTS = { "traits", "actions", "bonusactions", "reactions", "legendaryactions", "lairactions", "innatespells", "spells" };

-------------------------------------------------------------------------------
-- Init
-------------------------------------------------------------------------------

function start()
	if ActionsManager and ActionsManager.actionDirect and not fOriginalActionDirect then
		fOriginalActionDirect = ActionsManager.actionDirect;
		ActionsManager.actionDirect = TableLinkActions.actionDirectOverride;
	end
	if ActionsManager and ActionsManager.roll and not fOriginalRoll then
		fOriginalRoll = ActionsManager.roll;
		ActionsManager.roll = TableLinkActions.rollOverride;
	end
	if ActionsManager and ActionsManager.createActionMessage and not fOriginalCreateMessage then
		fOriginalCreateMessage = ActionsManager.createActionMessage;
		ActionsManager.createActionMessage = TableLinkActions.createActionMessageOverride;
	end
	if TargetingManager and TargetingManager.getFullTargets and not fOriginalGetFullTargets then
		fOriginalGetFullTargets = TargetingManager.getFullTargets;
		TargetingManager.getFullTargets = TableLinkActions.getFullTargetsOverride;
	end
	-- Rulesets with their own chat cards (SWADE) never call createActionMessage:
	-- their result handlers build the message and deliver it. So while a device
	-- roll's result is being handled, its chat messages are tagged on delivery.
	if ActionsManager and ActionsManager.resolveAction and not fOriginalResolveAction then
		fOriginalResolveAction = ActionsManager.resolveAction;
		ActionsManager.resolveAction = TableLinkActions.resolveActionOverride;
	end
	if Comm and Comm.deliverChatMessage and not fOriginalDeliverChat then
		fOriginalDeliverChat = Comm.deliverChatMessage;
		pcall(function() Comm.deliverChatMessage = TableLinkActions.deliverChatMessageOverride; end);
		if Comm.deliverChatMessage ~= TableLinkActions.deliverChatMessageOverride then
			fOriginalDeliverChat = nil; -- this FGU won't let scripts replace it
		end
	end
	-- Savage Worlds rolls with its own RollsManager instead of ActionsManager.
	-- The roll's custom data rides along through the throw, every ace and the
	-- chat card, so device rolls are marked there.
	if RollsManager and RollsManager.throwDice and not fOriginalSWThrow then
		fOriginalSWThrow = RollsManager.throwDice;
		RollsManager.throwDice = TableLinkActions.swThrowOverride;
	end
	if RollsManager and RollsManager.createRollMessage and not fOriginalSWRollMessage then
		fOriginalSWRollMessage = RollsManager.createRollMessage;
		RollsManager.createRollMessage = TableLinkActions.swRollMessageOverride;
	end
	TableLinkActions.registerStandardKinds();
	if TableLinkCyberpunk then
		TableLinkCyberpunk.registerKinds();
	end
end

function registerKind(sKind, fn, fSupported)
	_tKinds[sKind] = { fn = fn, supported = fSupported or function() return true; end };
end

function isKindSupported(sKind)
	local t = _tKinds[sKind];
	return t ~= nil and t.supported();
end

function getSupportedKinds()
	local tOut = {};
	for sKind, _ in pairs(_tKinds) do
		if TableLinkActions.isKindSupported(sKind) then
			table.insert(tOut, sKind);
		end
	end
	table.sort(tOut);
	return tOut;
end

function describeSupport()
	return table.concat(TableLinkActions.getSupportedKinds(), ", ");
end

-------------------------------------------------------------------------------
-- Hooks
-------------------------------------------------------------------------------

local function now()
	local bOK, n = pcall(function() return os.time(); end);
	return (bOK and type(n) == "number") and n or 0;
end

local function actorPath(rActor)
	if not rActor then
		return "";
	end
	return ActorManager.getCreatureNodeName(rActor) or "";
end

-- The device context for a roll made by rSource: the action being performed
-- right now, or a recent device action by the same actor (queued follow-ups).
function getDeviceContext(rSource)
	local sActor = actorPath(rSource);
	if sActor == "" then
		return nil;
	end
	if _tCtx and _tCtx.sActor == sActor then
		return _tCtx;
	end
	local t = _tRecent[sActor];
	if t and (now() - t.nTime) <= RECENT_SECONDS then
		return t;
	end
	return nil;
end

local function buildTargetGroups(sDragType, tTargets)
	local sTargeting = nil;
	if GameManager and GameManager.getActionProperty then
		sTargeting = GameManager.getActionProperty(sDragType, "sTargeting");
	end
	if not sTargeting then
		return nil; -- this action type doesn't use targets (skills, checks...)
	end
	if sTargeting == "each" and #tTargets > 1 then
		local tGroups = {};
		for _, rTarget in ipairs(tTargets) do
			table.insert(tGroups, { rTarget });
		end
		return tGroups;
	end
	return { tTargets };
end

function actionDirectOverride(rActor, sDragType, rRolls, vPreTargeted)
	if _tCtx and _tCtx.tTargets and not vPreTargeted and rRolls and actorPath(rActor) == _tCtx.sActor then
		local bSelf = (#rRolls == 1) and rRolls[1] and rRolls[1].bSelfTarget;
		if not bSelf then
			vPreTargeted = buildTargetGroups(sDragType, _tCtx.tTargets);
		end
	end
	return fOriginalActionDirect(rActor, sDragType, rRolls, vPreTargeted);
end

function getFullTargetsOverride(rActor, ...)
	if _tCtx and _tCtx.tTargets and actorPath(rActor) == _tCtx.sActor then
		local tCopy = {};
		for _, rTarget in ipairs(_tCtx.tTargets) do
			table.insert(tCopy, rTarget);
		end
		return tCopy;
	end
	return fOriginalGetFullTargets(rActor, ...);
end

function rollOverride(rSource, vTargets, rRoll, bMultiTarget)
	local tDev = rRoll and TableLinkActions.getDeviceContext(rSource);
	if tDev then
		-- Mark the roll; the "[via device]" tag goes on its chat message, never
		-- on rRoll.sDesc: rulesets read data back from the description (5E
		-- effects are encoded there, and a tag would corrupt "DMG: 2d6").
		rRoll.sTableLink = tDev.sDevice;
		rRoll.sTableLinkActor = tDev.sActor;
		if tDev.bManual and TableLinkActions.canEnterManually(rRoll) then
			if DiceManager and DiceManager.onPreEncodeRoll then
				DiceManager.onPreEncodeRoll(rRoll);
			end
			rRoll.sTableLinkManual = tDev.sDevice;
			if bMultiTarget then
				ManualRollManager.addRoll(rRoll, rSource, vTargets);
			else
				ManualRollManager.addRoll(rRoll, rSource, { vTargets });
			end
			return;
		end
	end
	return fOriginalRoll(rSource, vTargets, rRoll, bMultiTarget);
end

-- Rolls with plain dice can be typed in; dice expressions (4d6d1...) and dice
-- tower rolls can't.
function canEnterManually(rRoll)
	if not (ManualRollManager and ManualRollManager.addRoll) then
		return false;
	end
	if rRoll.bTower or not rRoll.aDice or rRoll.aDice.expr or #rRoll.aDice == 0 then
		return false;
	end
	if OptionsManager and OptionsManager.isOption and OptionsManager.isOption("MANUALROLL", "on") then
		return false; -- the ruleset already sends every roll to the manual window
	end
	return true;
end

-- Device rolls stay visible to players even if the host hides GM rolls
-- (option "Show GM rolls" off); explicitly secret rolls stay secret.
function createActionMessageOverride(rSource, rRoll, ...)
	local rMessage = fOriginalCreateMessage(rSource, rRoll, ...);
	TableLinkActions.tagDeviceMessage(rMessage, rSource, rRoll);
	-- FGU strips the dice from the copy of a chat message that receive
	-- callbacks get (only "hasdice" is left), so keep them for the chat mirror.
	-- Always here: FGU may let us replace Comm.deliverChatMessage without the
	-- rulesets' calls ever reaching our version.
	if rMessage and TableLinkExport and TableLinkExport.rememberMessageDice then
		pcall(TableLinkExport.rememberMessageDice, rMessage);
	end
	return rMessage;
end

-- Marks a chat message as a device roll: "[via device]" on the text, visible to
-- everyone unless the roll is secret, and sent by the character. Rulesets that
-- show who rolled for a PC (SWADE: "[GM] Ruven") lose the "[GM]": the player
-- rolled it, the device tag says where.
function tagDeviceMessage(rMessage, rSource, rRoll)
	if type(rMessage) ~= "table" or type(rRoll) ~= "table" or (rRoll.sTableLink or "") == "" then
		return;
	end
	local sTag = string.format("[via %s]", rRoll.sTableLink);
	if not tostring(rMessage.text or ""):find(sTag, 1, true) then
		rMessage.text = tostring(rMessage.text or "") .. " " .. sTag;
	end
	if not TableLinkActions.isTrue(rRoll.bSecret) then
		rMessage.secret = false;
	end
	local sSender = tostring(rMessage.sender or ""):gsub("^%s*%[GM%]%s*", "");
	if sSender == "" then
		sSender = TableLinkActions.getActorName(rSource, rRoll);
	end
	if sSender ~= "" then
		rMessage.sender = sSender;
	end
end

function getActorName(rSource, rRoll)
	if not rSource and (rRoll.sTableLinkActor or "") ~= "" then
		rSource = ActorManager.resolveActor(rRoll.sTableLinkActor);
	end
	if not rSource then
		return "";
	end
	if has(ActorManager, "getDisplayName") then
		local bOK, s = pcall(ActorManager.getDisplayName, rSource);
		if bOK and type(s) == "string" and s ~= "" then
			return s;
		end
	end
	return tostring(rSource.sName or "");
end

-- The dice of a roll landed and the ruleset handles the result. A device roll
-- is remembered meanwhile so the messages its handler delivers get tagged.
function resolveActionOverride(rSource, rTarget, rRoll, ...)
	if type(rRoll) ~= "table" or (rRoll.sTableLink or "") == "" then
		return fOriginalResolveAction(rSource, rTarget, rRoll, ...);
	end
	local tPrev = _tResolving;
	_tResolving = { rSource = rSource, rRoll = rRoll };
	local bOK, vResult = pcall(fOriginalResolveAction, rSource, rTarget, rRoll, ...);
	_tResolving = tPrev;
	if not bOK then
		error(vResult, 0);
	end
	return vResult;
end

-- Only the roll's own card (it carries the dice) is tagged; follow-ups the
-- handler posts meanwhile ("[Bear] Toughness: 10 -> Unharmed!") are left alone.
-- Every message's dice are remembered for the chat mirror (FGU strips them
-- from the copy receive callbacks get), including rulesets with their own
-- chat cards (Savage Worlds), which never go through createActionMessage.
function deliverChatMessageOverride(rMessage, ...)
	if _tResolving and type(rMessage) == "table" and type(rMessage.dice) == "table" then
		TableLinkActions.tagDeviceMessage(rMessage, _tResolving.rSource, _tResolving.rRoll);
	end
	-- Rulesets that add to a card after building it (Savage Worlds: "Agility
	-- [via Tablet] (1)") would bury the device tag; it goes back at the end,
	-- where the companion looks for it.
	if type(rMessage) == "table" and type(rMessage.text) == "string" then
		local sBefore, sTag, sAfter = rMessage.text:match("^(.-)%s*(%[via [^%]]*%])(.-)$");
		if sTag and sAfter:match("%S") then
			rMessage.text = sBefore .. sAfter .. " " .. sTag;
		end
	end
	if type(rMessage) == "table" and type(rMessage.dice) == "table" and TableLinkExport and TableLinkExport.rememberMessageDice then
		pcall(TableLinkExport.rememberMessageDice, rMessage);
	end
	return fOriginalDeliverChat(rMessage, ...);
end

-- Savage Worlds: a device roll is sent by the character ("Test", not
-- "[GM] Test") and its custom data remembers the device.
function swThrowOverride(sType, aDices, nMod, sDesc, rCustomData, rSource, vTargets, ...)
	if _tCtx then
		rCustomData = rCustomData or {};
		rCustomData.tablelink = _tCtx.sDevice;
		local sSender = tostring(rCustomData.sender or ""):gsub("^%[[^%]]*%]%s*", "");
		if sSender == "" then
			sSender = TableLinkActions.getActorName(nil, { sTableLinkActor = _tCtx.sActor });
		end
		if sSender ~= "" then
			rCustomData.sender = sSender;
		end
	end
	return fOriginalSWThrow(sType, aDices, nMod, sDesc, rCustomData, rSource, vTargets, ...);
end

-- Savage Worlds builds each chat card of a roll here: tag device rolls.
function swRollMessageOverride(rRoll, ...)
	local rMessage = fOriginalSWRollMessage(rRoll, ...);
	local rCustom = type(rRoll) == "table" and rRoll.rCustom;
	if type(rCustom) == "table" and (rCustom.tablelink or "") ~= "" then
		TableLinkActions.tagDeviceMessage(rMessage, nil, { sTableLink = tostring(rCustom.tablelink) });
	end
	-- FGU strips the dice from the copy chat callbacks get; the card is edited
	-- further before it's sent, so remember the card itself.
	if TableLinkExport and TableLinkExport.rememberMessageCard then
		pcall(TableLinkExport.rememberMessageCard, rMessage);
	end
	return rMessage;
end

-- Savage Worlds (SWADE) rolls traits, attacks and damage with TraitManager,
-- which takes its own actor shortcut { class = "pc"/"ct"/"npc", recordname }.
function isSwade()
	return has(TraitManager, "rollAttack") and has(TraitManager, "rollTrait") and has(CharacterManager, "getActorShortcut");
end

function swadeActor(rActor)
	local nodeActor = ActorManager.getCreatureNode(rActor);
	local sPath = nodeActor and DB.getPath(nodeActor) or "";
	local sType = "npc";
	if sPath:match("^charsheet%.") then
		sType = "pc";
	elseif sPath:match("^combattracker%.") then
		sType = "ct";
	end
	return CharacterManager.getActorShortcut(sType, nodeActor), sType, nodeActor;
end

-- Old School Essentials rolls checks, skills and initiative with its own
-- RollManager: dice, a bonus, and the number to roll under as text.
function isOSE()
	return has(RollManager, "performRoll") and ActorManagerOSE ~= nil;
end

local function oseLabel(sKey, sFallback)
	if Interface and Interface.getString then
		local s = Interface.getString(sKey);
		if (s or "") ~= "" then
			return s;
		end
	end
	return sFallback;
end

function performOSECheck(rActor, sStat)
	local nodeActor = ActorManager.getCreatureNode(rActor);
	local nScore = DB.getValue(nodeActor, "abilities." .. sStat .. ".score", 0);
	local sName = oseLabel(sStat, sStat:sub(1, 1):upper() .. sStat:sub(2));
	RollManager.performRoll(nil, rActor, "check", { "d20" }, 0, sName, tostring(nScore));
end

-- A skill (skilllist.*): its chance with its die (d100 unless the d6 option
-- covers it: "on_all", or "on_thief" for thieves), as the sheet does.
function performOSESkill(rActor, nodeSkill)
	local nodeChar = ActorManager.getCreatureNode(rActor);
	local sDice = DB.getValue(nodeSkill, "dice", "d100");
	if sDice == "" then
		sDice = "d100";
	end
	local bD6 = OptionsManager and OptionsManager.isOption and OptionsManager.isOption("OPT_D6", "on_all");
	if not bD6 and OptionsManager and OptionsManager.isOption and OptionsManager.isOption("OPT_D6", "on_thief") then
		for _, vClass in ipairs(DB.getChildList(nodeChar, "classes")) do
			if DB.getValue(vClass, "name", ""):lower() == "thief" then
				bD6 = true;
			end
		end
	end
	local sName = DB.getValue(nodeSkill, "name", "");
	RollManager.performRoll(nil, rActor, "skill", { bD6 and "d6" or sDice }, DB.getValue(nodeSkill, "bonus", 0),
		sName:sub(1, 1):upper() .. sName:sub(2), tostring(DB.getValue(nodeSkill, "chance", 0)));
end

-- Cypher System: stat, defense, skill and initiative rolls take an action
-- table and go through payCostAndRoll (Effort and costs), like its sheet.
function isCypher()
	return has(ActionStat, "payCostAndRoll") and has(CharStatManager, "getDefense");
end

local function capitalized(s)
	return s:sub(1, 1):upper() .. s:sub(2);
end

function performCypherSkill(rActor, nodeSkill)
	local sStat = DB.getValue(nodeSkill, "stat", "");
	if has(RollManager, "resolveStat") then
		sStat = RollManager.resolveStat(sStat);   -- blank is Might
	end
	ActionSkill.payCostAndRoll(nil, rActor, {
		label = DB.getValue(nodeSkill, "name", ""), sSkill = DB.getValue(nodeSkill, "name", ""), sStat = sStat,
		nTraining = DB.getValue(nodeSkill, "training", 1), nAssets = DB.getValue(nodeSkill, "asset", 0),
		nModifier = DB.getValue(nodeSkill, "misc", 0),
	});
end

local function cypherStat(s, sDefault)
	if has(RollManager, "resolveStat") then
		return RollManager.resolveStat(s, sDefault);
	end
	return (s ~= "" and s) or sDefault or "might";
end

-- A Cypher weapon (attacklist.*), as its sheet row builds the attack; uses ammo
-- when the weapon does, and won't fire without it.
function performCypherAttack(rActor, node)
	local rAction = {
		sType = "attack", label = DB.getValue(node, "name", ""), sAttackRange = DB.getValue(node, "atkrange", ""),
		sStat = cypherStat(DB.getValue(node, "stat", "")),
		sDefenseStat = cypherStat(DB.getValue(node, "defensestat", ""), "speed"),
		nTraining = DB.getValue(node, "training", 1), nAssets = DB.getValue(node, "asset", 0),
		nModifier = DB.getValue(node, "modifier", 0), nLevel = DB.getValue(node, "level", 0),
		nCost = DB.getValue(node, "cost", 0), sCostStat = DB.getValue(node, "coststat", ""),
	};
	if rAction.nCost > 0 and rAction.sCostStat == "" then
		rAction.sCostStat = rAction.sStat;
	end
	if DB.getValue(node, "type", "") == "" then
		rAction.sWeaponType = DB.getValue(node, "weapontype", "");
	end
	local bAmmo = DB.getValue(node, "useammo", "no") == "yes";
	local nCur, nMax, nPer = DB.getValue(node, "ammo", 0), DB.getValue(node, "maxammo", 0), DB.getValue(node, "ammoperattack", 1);
	if bAmmo and nCur + nPer > nMax then
		return false, "out of ammo";
	end
	if ActionAttack.payCostAndRoll(nil, rActor, rAction) and bAmmo then
		DB.setValue(node, "ammo", "number", math.max(math.min(nCur + nPer, nMax), 0));
	end
end

function performCypherDamage(rActor, node)
	local rAction = {
		sType = "damage", label = DB.getValue(node, "name", ""), nDamage = DB.getValue(node, "damage", 0),
		sStat = cypherStat(DB.getValue(node, "stat", "")), sDamageStat = cypherStat(DB.getValue(node, "damagestat", "")),
		sDamageType = DB.getValue(node, "damagetype", ""), nCost = 0,
		bPiercing = DB.getValue(node, "pierce", "") == "yes",
	};
	if rAction.bPiercing then
		rAction.nPierceAmount = DB.getValue(node, "pierceamount", 0);
	end
	ActionDamage.payCostAndRoll(nil, rActor, rAction);
end

function isDaggerheart()
	return has(ActorManagerDH, "getBaseDice") and has(PowerManagerDH, "collectStat") and has(ActionPower, "performAction");
end

-- A Daggerheart trait roll as the sheet's trait buttons make it: the Hope and
-- Fear dice (duality) + the trait; a reaction roll is a save against the trait.
function performDaggerheartTrait(rActor, sTrait, bReaction)
	if bReaction and has(ActionPower, "getSaveVsRoll") then
		local rAction = { label = sTrait, save = sTrait, sTarget = "self" };
		ActionsManager.performAction(nil, rActor, ActionPower.getSaveVsRoll(rActor, rAction));
		return;
	end
	local sLabel = sTrait;
	if Interface and Interface.getString then
		local s = Interface.getString("trait_title_" .. sTrait);
		if (s or "") ~= "" then
			sLabel = s;
		end
	end
	local rAction = { type = "attack", label = sLabel, bDuality = true, clauses = {} };
	table.insert(rAction.clauses, {
		dice = ActorManagerDH.getBaseDice(rActor), stat = "", statmult = 1,
		modifier = PowerManagerDH.collectStat(rActor, sTrait), statmod = sTrait,
	});
	ActionPower.performAction(nil, rActor, rAction);
end

function isTrue(v)
	return v == true or v == 1 or v == "1" or v == "true";
end

-------------------------------------------------------------------------------
-- Commands
-------------------------------------------------------------------------------

local function resolveTargets(tPaths)
	local tTargets = {};
	for _, sPath in ipairs(tPaths or {}) do
		local rTarget = ActorManager.resolveActor(sPath);
		if rTarget then
			table.insert(tTargets, rTarget);
		end
	end
	return tTargets;
end

function cmdPerform(tCmd)
	local rActor = ActorManager.resolveActor(tCmd.actor or "");
	if not rActor then
		return false, "unknown actor: " .. tostring(tCmd.actor);
	end
	local tKind = _tKinds[tCmd.kind or ""];
	if not tKind or not tKind.supported() then
		return false, "action not supported in this ruleset: " .. tostring(tCmd.kind);
	end
	local tTargets = resolveTargets(tCmd.targets);
	local sActor = actorPath(rActor);
	_tCtx = {
		sActor = sActor,
		sDevice = TableLinkActions.cleanDeviceName(tCmd.device),
		tTargets = (#tTargets > 0) and tTargets or nil,
		bManual = TableLinkActions.isTrue(tCmd.manual),
	};
	_tRecent[sActor] = { sActor = sActor, sDevice = _tCtx.sDevice, bManual = _tCtx.bManual, nTime = now() };
	-- Desktop modifier buttons the device chose (5E: ADV, DIS, PLUS2, MINUS2,
	-- PLUS5, MINUS5). FGU clears each key when a roll reads it; anything still
	-- set afterwards is cleared so it can't leak into the GM's next roll.
	local tKeys = TableLinkActions.setModifierKeys(tCmd.keys);
	local bOK, vResult, sErr = pcall(tKind.fn, rActor, tCmd);
	TableLinkActions.clearModifierKeys(tKeys);
	_tCtx = nil;
	if not bOK then
		return false, tostring(vResult);
	end
	if vResult == false then
		return false, sErr or "action failed";
	end
	return true;
end

function setModifierKeys(tKeys)
	local tSet = {};
	if type(tKeys) ~= "table" or not (ModifierManager and ModifierManager.setKey) then
		return tSet;
	end
	for _, sKey in ipairs(tKeys) do
		if type(sKey) == "string" and sKey:match("^[A-Z0-9_]+$") and #tSet < 8 then
			ModifierManager.setKey(sKey, true);
			table.insert(tSet, sKey);
		end
	end
	return tSet;
end

function clearModifierKeys(tKeys)
	for _, sKey in ipairs(tKeys or {}) do
		if ModifierManager.getRawKey and ModifierManager.getRawKey(sKey) then
			ModifierManager.setKey(sKey, false);
		end
	end
end

function cleanDeviceName(s)
	s = tostring(s or "device"):gsub("[%[%]\r\n]", ""):sub(1, 40);
	if s == "" then
		s = "device";
	end
	return s;
end

-- The actor's combat tracker entry. While a character is shapeshifted with the
-- Polymorphism extension, its entry is the form's, which points back to the
-- character through "polymorphism_originator".
function getActorCTNode(rActor)
	local nodeCT = ActorManager.getCTNode(rActor);
	if nodeCT then
		return nodeCT;
	end
	local sActor = actorPath(rActor);
	if sActor ~= "" and CombatManager and CombatManager.getCombatantNodes then
		for _, v in pairs(CombatManager.getCombatantNodes()) do
			if DB.getValue(v, "polymorphism_originator", "") == sActor then
				return v;
			end
		end
	end
	return nil;
end

-- Forms a character can take with the Polymorphism extension (only when it's
-- loaded): journals "shape_info" { actor, filters = { "Wild Shape", ... } }.
-- The forms themselves are on the character (polymorphism.* entries), which
-- devices already have.
function cmdShapeInfo(tCmd)
	if not (PolymorphismManager and PolymorphismManager.buildPolyFilterList) then
		return false, "the Polymorphism extension isn't loaded";
	end
	local rActor = ActorManager.resolveActor(tCmd.actor or "");
	local nodeChar = rActor and ActorManager.getCreatureNode(rActor);
	if not nodeChar then
		return false, "unknown actor";
	end
	local bOK, tFilters = pcall(PolymorphismManager.buildPolyFilterList, nodeChar, not ActorManager.isPC(rActor));
	TableLink.emit({ type = "shape_info", actor = actorPath(rActor), filters = (bOK and type(tFilters) == "table") and tFilters or {} });
	return true;
end

-- Sets the actor's combat tracker targets (shown on the map like normal targeting).
function cmdSetTargets(tCmd)
	local rActor = ActorManager.resolveActor(tCmd.actor or "");
	if not rActor then
		return false, "unknown actor";
	end
	local nodeCT = TableLinkActions.getActorCTNode(rActor);
	if not nodeCT then
		return false, "actor is not in the combat tracker";
	end
	TargetingManager.clearCTTargets(nodeCT);
	for _, sPath in ipairs(tCmd.targets or {}) do
		local nodeTarget = DB.findNode(sPath);
		if nodeTarget then
			TargetingManager.addCTTarget(nodeCT, nodeTarget);
		end
	end
	return true;
end

-- Speak in chat as the character.
function cmdChat(tCmd)
	local sText = tostring(tCmd.text or "");
	if sText == "" then
		return false, "empty message";
	end
	local rActor = nil;
	if (tCmd.actor or "") ~= "" then
		rActor = ActorManager.resolveActor(tCmd.actor);
	end
	local msg;
	if rActor and ChatManager.createBaseMessage then
		msg = ChatManager.createBaseMessage(rActor);
	else
		msg = { sender = TableLinkActions.cleanDeviceName(tCmd.device) };
	end
	msg.font = (tCmd.emote and "emotefont") or "chatfont";
	msg.mode = (tCmd.emote and "emote") or "chat";
	msg.text = sText;
	Comm.deliverChatMessage(msg);
	return true;
end

-- Take an item (or some of a stack) from the party sheet's inventory.
-- CoreRPG's item transfer moves it: the party count goes down or the entry is
-- removed, and a "[Party] -> [Ruven]" line is posted to chat.
function cmdTakeItem(tCmd)
	local sSource = tostring(tCmd.source or "");
	if not sSource:match("^partysheet%.treasureparcelitemlist%.[^%.@]+$") then
		return false, "only party sheet items can be taken";
	end
	local nodeSource = DB.findNode(sSource);
	if not nodeSource then
		return false, "that item is no longer on the party sheet";
	end
	local rActor = ActorManager.resolveActor(tCmd.actor or "");
	local nodeActor = rActor and ActorManager.getCreatureNode(rActor);
	if not nodeActor then
		return false, "unknown actor";
	end
	if not (ItemManager and ItemManager.addItemToList) then
		return false, "item transfer not supported in this ruleset";
	end
	local sList = "inventorylist";
	if ItemManager.getTargetInventoryListPath then
		sList = ItemManager.getTargetInventoryListPath(nodeActor, "item") or sList;
	end
	local nHave = DB.getValue(nodeSource, "count", 1);
	if nHave < 1 then
		nHave = 1;
	end
	local nCount = math.floor(tonumber(tCmd.count) or 1);
	nCount = math.max(1, math.min(nCount, nHave));
	ItemManager.addItemToList(DB.getPath(nodeActor, sList), "item", nodeSource, nCount >= nHave, nCount);
	return true;
end

-- The texts FGU's own sheet shows next to action buttons, so devices can
-- label them ("1d8+3", "Melee +5", "Dex DC 13"). Journals an "action_texts"
-- event { actor, texts = { [node path or path#part] = text } }.
function cmdActionTexts(tCmd)
	local rActor = ActorManager.resolveActor(tCmd.actor or "");
	local nodeActor = rActor and ActorManager.getCreatureNode(rActor);
	if not nodeActor then
		return false, "unknown actor";
	end
	local tTexts = {};
	local function put(sKey, fn, ...)
		local bOK, s = pcall(fn, ...);
		if bOK and type(s) == "string" and s ~= "" then
			tTexts[sKey] = (s:gsub("[\r\n]+", " + "));
		end
	end
	-- Power/spell/feature actions
	for _, nodePower in ipairs(DB.getChildList(nodeActor, "powers")) do
		for _, nodeAction in ipairs(DB.getChildList(nodePower, "actions")) do
			local sPath = DB.getPath(nodeAction);
			if has(PowerActionManagerCore, "getActionText") then
				put(sPath, PowerActionManagerCore.getActionText, nodeAction, {});
			elseif has(PowerManager, "getActionText") then
				put(sPath, PowerManager.getActionText, nodeAction, { sType = DB.getValue(nodeAction, "type", "") });
			end
			-- Older 5E cast actions with their save on the cast action
			if DB.getValue(nodeAction, "type", "") == "cast" and DB.getValue(nodeAction, "savetype", "") ~= ""
					and has(PowerManager, "getSaveActionData") and has(PowerManager, "evalAction") then
				put(sPath .. "#save", function()
					local rAction = PowerManager.getSaveActionData(nodeAction);
					PowerManager.evalAction(rActor, nodePower, rAction);
					return string.format("%s DC %d", StringManager.capitalize(rAction.save:sub(1, 3)), rAction.savemod or 0);
				end);
			end
		end
	end
	-- Weapons (5E; stored attack totals for PF2 / 3.5E / SFRPG: "#attack1"...)
	for _, nodeWeapon in ipairs(DB.getChildList(nodeActor, "weaponlist")) do
		local sPath = DB.getPath(nodeWeapon);
		for nOrder = 1, TableLinkActions.getAttackCount(nodeWeapon) do
			local nStored = TableLinkActions.getStoredAttack(nodeWeapon, nOrder);
			if nStored then
				tTexts[sPath .. "#attack" .. nOrder] = string.format("%+d", nStored);
			end
		end
		if has(CharWeaponManager, "getAttackBonus") then
			put(sPath .. "#attack", function()
				return string.format("%+d", (CharWeaponManager.getAttackBonus(rActor, nodeWeapon)));
			end);
		end
		if has(CharWeaponManager, "buildDamageString") then
			put(sPath .. "#damage", CharWeaponManager.buildDamageString, rActor, nodeWeapon);
		end
	end
	TableLink.emit({ type = "action_texts", actor = actorPath(rActor), texts = tTexts });
	return true;
end

-- Rollable abilities parsed from an NPC's text (5E): journals an
-- "actor_actions" event { actor, powers = { [power path] = { {type,label}... } } }.
function cmdActorActions(tCmd)
	local rActor = ActorManager.resolveActor(tCmd.actor or "");
	local nodeActor = rActor and ActorManager.getCreatureNode(rActor);
	if not nodeActor then
		return false, "unknown actor";
	end
	if not (PowerManager and PowerManager.parseNPCPowerDesc) then
		return false, "NPC abilities not supported in this ruleset";
	end
	local tPowers = {};
	for _, sList in ipairs(NPC_POWER_LISTS) do
		for _, nodePower in ipairs(DB.getChildList(nodeActor, sList)) do
			local bOK, tAbilities = pcall(PowerManager.parseNPCPowerDesc, nodePower);
			if bOK and type(tAbilities) == "table" and #tAbilities > 0 then
				local sDesc = DB.getValue(nodePower, "desc", ""):gsub("’", "'"):gsub("–", "-");
				local tOut = {};
				for _, tAbility in ipairs(tAbilities) do
					local sLabel = "";
					if tAbility.startpos and tAbility.endpos then
						sLabel = sDesc:sub(tAbility.startpos, tAbility.endpos - 1);
					end
					table.insert(tOut, { type = tostring(tAbility.type or ""), label = StringManager.trim(sLabel) });
				end
				tPowers[DB.getPath(nodePower)] = tOut;
			end
		end
	end
	TableLink.emit({ type = "actor_actions", actor = actorPath(rActor), powers = tPowers });
	return true;
end

-------------------------------------------------------------------------------
-- Action kinds. Each is enabled only when the ruleset has the functions it
-- calls, so this stays ruleset-generic: 5E (and rulesets built on it) get
-- everything; plain CoreRPG gets dice, power actions and chat.
-------------------------------------------------------------------------------

local function findNode(tCmd)
	local node = DB.findNode(tCmd.node or "");
	if not node then
		error("record not found: " .. tostring(tCmd.node));
	end
	return node;
end

-- Is this node inside the actor's own record? (A device can only use its own sheet.)
-- 5E's PowerManager.convertParseAbilityToAction gained an actor argument:
-- (rActor, nodePower, tAbility) now, (nodePower, tAbility) in older rulesets.
-- Lua can't ask a function how many arguments it takes, so try the current
-- form, then the older one; a real action has a type.
function npcAbilityToAction(rActor, nodePower, tAbility)
	local function valid(bOK, r)
		return bOK and type(r) == "table" and r.type ~= nil and r or nil;
	end
	return valid(pcall(PowerManager.convertParseAbilityToAction, rActor, nodePower, tAbility))
		or valid(pcall(PowerManager.convertParseAbilityToAction, nodePower, tAbility));
end

local function checkOwnNode(rActor, sNodePath)
	local sActor = ActorManager.getCreatureNodeName(rActor) or "";
	if sActor == "" or sNodePath:sub(1, #sActor + 1) ~= (sActor .. ".") then
		error("record does not belong to the actor: " .. tostring(sNodePath));
	end
end

-- For kinds registered by other scripts (tablelink_cyberpunk.lua): the
-- command's record, which must be in the actor's own sheet.
function getOwnNode(rActor, tCmd)
	checkOwnNode(rActor, tCmd.node or "");
	return findNode(tCmd);
end

function isCyberpunk()
	return TableLinkCyberpunk ~= nil and TableLinkCyberpunk.isActive();
end

-- How a skill record is rolled (see the "skill" kind).
function getSkillStyle(nodeSkill)
	if DB.getType(DB.getPath(nodeSkill, "characteristic")) or DB.getType(DB.getPath(nodeSkill, "characteristicDM")) then
		return "named";
	end
	if has(ActionSkill, "performPCRoll") and DB.getValue(nodeSkill, "label", "") ~= "" then
		return "pc";
	end
	return "node";
end

-- Traveller (MGT2) weapons: the attack roll is built by the sheet window, so we
-- rebuild it the same way from the stored "attack" total.
function isTravellerWeapon()
	return has(ActionRange, "addWeaponRangeData") and has(WeaponTraits, "parse") and has(DiceRollManager, "getActorDice");
end

function performTravellerAttack(rActor, node)
	local sName = DB.getValue(node, "name", "");
	local sRange = DB.getValue(node, "range", "");
	local nTotal = DB.getValue(node, "attack", 0);
	local sAttribute = DB.getValue(node, "characteristic", "");
	local nodeChar = ActorManager.getCreatureNode(rActor);
	local nCombatStatDM = 0;
	if sAttribute ~= "" and GameSystem and GameSystem.calculateCharacteristicDM then
		local sShort = sAttribute:sub(1, 3):lower();
		local nStat = DB.getValue(nodeChar, "woundtrack." .. sShort, 0) + DB.getValue(nodeChar, "attributes." .. sShort .. "_equipment", 0);
		nCombatStatDM = GameSystem.calculateCharacteristicDM(nStat);
	end
	local sType = (sRange:lower() ~= "melee") and "R" or sRange:sub(1, 1);
	local _, nStackMod = ModifierStack.getStack(true);
	local sDesc = "[ATTACK (" .. sType .. ")] " .. sName .. " [2D";
	if nTotal > 0 then
		sDesc = sDesc .. "+" .. nTotal .. "]";
	elseif nTotal < 0 then
		sDesc = sDesc .. nTotal .. "]";
	else
		sDesc = sDesc .. "]";
	end
	if nStackMod > 0 then
		sDesc = sDesc .. "\n + [MOD +" .. nStackMod .. "]";
	elseif nStackMod < 0 then
		sDesc = sDesc .. "\n + [MOD " .. nStackMod .. "]";
	end
	local rRoll = {
		sType = "attack",
		sDamage = DB.getValue(node, "damage", ""),
		sDesc = sDesc,
		aDice = DiceRollManager.getActorDice({ "d6", "d6" }, rActor),
		nMod = nStackMod + nTotal,
		nTotal = nTotal,
		sSkillStat = sAttribute,
		nSkillMod = 0,
		nStatMod = nCombatStatDM,
		sWeaponTraits = DB.getValue(node, "traits", ""):lower(),
		sWeaponrateoffire = DB.getValue(node, "rateoffire", ""):lower(),
		node = node,
		sWeaponNode = DB.getPath(node),
		sRangeScale = "personal",
		sRangeUnit = "m",
	};
	ActionRange.addWeaponRangeData(rRoll, node, rRoll.sRangeScale, rRoll.sRangeUnit);
	if ActionsManager2 and ActionsManager2.encodeAdvantage then
		ActionsManager2.encodeAdvantage(rRoll);
	end
	-- Ammo, like the sheet: auto-fire traits can use several rounds.
	local nMagazine = DB.getValue(node, "magazine", 0);
	if nMagazine > 0 then
		local nAmmo = DB.getValue(node, "ammo", 0);
		local nUse = 1;
		if WeaponTraits.getAutoAmmo then
			nUse = WeaponTraits.getAutoAmmo(WeaponTraits.parse(rRoll.sWeaponTraits), rRoll.sWeaponrateoffire) or 1;
		end
		DB.setValue(node, "ammo", "number", math.max(nAmmo - nUse, 0));
	end
	ActionsManager.performAction(nil, rActor, rRoll);
end

-- The total the sheet shows for a weapon's nth attack, when it stores one:
-- Pathfinder 2E "attack1..3" (multiple attack penalty included), 3.5E/PFRPG
-- "attackview1..4" (iterative attacks), SFRPG "attack0".
function getStoredAttack(nodeWeapon, nOrder)
	for _, sField in ipairs({ "attack" .. nOrder, "attackview" .. nOrder }) do
		local n = DB.getValue(nodeWeapon, sField);
		if type(n) == "number" then
			return n;
		end
	end
	local n = DB.getValue(nodeWeapon, "attack0");
	return type(n) == "number" and n or nil;
end

-- How many attacks the sheet offers for a weapon (PF2: 3, 3.5E: by BAB).
function getAttackCount(nodeWeapon)
	local n = DB.getValue(nodeWeapon, "attacks", 1);
	return math.max(1, math.min(4, type(n) == "number" and n or 1));
end

-- Attack bonus for the 3.5E family: what the sheet shows (stored on the
-- weapon), otherwise the same sum the 3.5E/PFRPG sheet makes for attack 1.
function getD20AttackBonus(rActor, nodeWeapon, rAttack, nOrder)
	local nStored = TableLinkActions.getStoredAttack(nodeWeapon, nOrder or 1);
	if nStored then
		return nStored;
	end
	local nodeChar = ActorManager.getCreatureNode(rActor);
	local nBonus = DB.getValue(nodeChar, "attackbonus.base", 0);
	local sStat = rAttack and rAttack.stat or "";
	if sStat ~= "" then
		nBonus = nBonus + DB.getValue(nodeChar, "abilities." .. sStat .. ".bonus", 0);
	end
	local sGroup = "melee";
	if rAttack and rAttack.cm then
		sGroup = "grapple";
	elseif rAttack and rAttack.range == "R" then
		sGroup = "ranged";
	end
	for _, sField in ipairs({ "size", "misc", "temporary" }) do
		nBonus = nBonus + DB.getValue(nodeChar, "attackbonus." .. sGroup .. "." .. sField, 0);
	end
	nBonus = nBonus + DB.getValue(nodeWeapon, "bonus", 0) + DB.getValue(nodeWeapon, "attack1modifier", 0);
	return nBonus;
end

function registerStandardKinds()
	-- Weapon attack (weaponlist entry). 5E builds the action with
	-- CharWeaponManager; the 3.5E family (3.5E, PFRPG, SFRPG...) with
	-- CharManager.getWeaponAttackRollStructures, where the sheet window adds up
	-- the bonus, so we do the same sum (SFRPG stores it in attack0).
	TableLinkActions.registerKind("attack", function(rActor, tCmd)
		checkOwnNode(rActor, tCmd.node or "");
		local nodeWeapon = findNode(tCmd);
		if TableLinkActions.isSwade() then
			TraitManager.rollAttack((TableLinkActions.swadeActor(rActor)), nodeWeapon); -- weapons and powers
			return;
		end
		if TableLinkActions.isCypher() then
			return TableLinkActions.performCypherAttack(rActor, nodeWeapon);
		end
		if TableLinkActions.isCyberpunk() then
			return TableLinkCyberpunk.attack(rActor, nodeWeapon, tCmd.sub, tCmd.range);
		end
		if has(WeaponManagerADND, "onAttackAction") then   -- AD&D 2E (THAC0, ammo)
			WeaponManagerADND.onAttackAction(nil, rActor, nodeWeapon);
			return;
		end
		if has(CharWeaponManager, "buildAttackAction") then
			local rAction = CharWeaponManager.buildAttackAction(rActor, nodeWeapon);
			if rAction.range == "R" and CharWeaponManager.decrementAmmo then
				CharWeaponManager.decrementAmmo(ActorManager.getCreatureNode(rActor), nodeWeapon);
			end
			ActionAttack.performRoll(nil, rActor, rAction);
			return;
		end
		if TableLinkActions.isTravellerWeapon() then
			TableLinkActions.performTravellerAttack(rActor, nodeWeapon);
			return;
		end
		-- "order": "full" is the 3.5E/PFRPG full attack: every iterative attack at once.
		if tCmd.order == "full" and has(ActionAttack, "getRoll") and has(ActionsManager, "performMultiAction") then
			local rRolls = {};
			for nOrder = 1, TableLinkActions.getAttackCount(nodeWeapon) do
				local _, rAttack = CharManager.getWeaponAttackRollStructures(nodeWeapon, nOrder);
				rAttack.order = nOrder;
				rAttack.modifier = TableLinkActions.getD20AttackBonus(rActor, nodeWeapon, rAttack, nOrder);
				table.insert(rRolls, ActionAttack.getRoll(rActor, rAttack));
			end
			if #rRolls > 1 and not (OptionsManager and OptionsManager.isOption and OptionsManager.isOption("RMMT", "off")) then
				for _, r in ipairs(rRolls) do
					r.sDesc = (r.sDesc or "") .. " [FULL]";
				end
			end
			ActionsManager.performMultiAction(nil, rActor, "attack", rRolls);
			return;
		end
		-- "order": which of the weapon's attacks (PF2 multiple attack penalty,
		-- 3.5E iterative attacks), as the sheet's attack 1/2/3 boxes.
		local nOrder = math.max(1, math.min(TableLinkActions.getAttackCount(nodeWeapon), math.floor(tonumber(tCmd.order) or 1)));
		local _, rAttack = CharManager.getWeaponAttackRollStructures(nodeWeapon, nOrder);
		rAttack.order = nOrder;
		rAttack.modifier = TableLinkActions.getD20AttackBonus(rActor, nodeWeapon, rAttack, nOrder);
		-- PF2's sheet spends ammunition on each attack.
		if type(DB.getValue(nodeWeapon, "attack1")) == "number" and has(CharManager, "decrementAmmo") then
			pcall(CharManager.decrementAmmo, ActorManager.getCreatureNode(rActor), nodeWeapon);
		end
		ActionAttack.performRoll(nil, rActor, rAttack);
	end, function()
		return TableLinkActions.isTravellerWeapon() or TableLinkActions.isSwade() or has(WeaponManagerADND, "onAttackAction") or TableLinkActions.isCypher()
			or TableLinkActions.isCyberpunk()
			or (has(ActionAttack, "performRoll") and (has(CharWeaponManager, "buildAttackAction") or has(CharManager, "getWeaponAttackRollStructures")));
	end);

	-- Weapon damage.
	TableLinkActions.registerKind("damage", function(rActor, tCmd)
		checkOwnNode(rActor, tCmd.node or "");
		local nodeWeapon = findNode(tCmd);
		if TableLinkActions.isSwade() then
			TraitManager.rollDamage((TableLinkActions.swadeActor(rActor)), nodeWeapon);
			return;
		end
		if TableLinkActions.isCypher() then
			TableLinkActions.performCypherDamage(rActor, nodeWeapon);
			return;
		end
		if TableLinkActions.isCyberpunk() then
			return TableLinkCyberpunk.damage(rActor, nodeWeapon);
		end
		-- AD&D 2E: damage is per entry of the weapon's damagelist; a weapon rolls its first.
		if has(WeaponManagerADND, "onDamageActionSingle") then
			local nodeDamage = nodeWeapon;
			if not DB.getPath(nodeWeapon):match("%.damagelist%.") then
				local aEntries = DB.getChildList(nodeWeapon, "damagelist");
				table.sort(aEntries, function(a, b) return DB.getName(a) < DB.getName(b); end);
				nodeDamage = aEntries[1];
			end
			if not nodeDamage then
				return false, "this weapon has no damage";
			end
			WeaponManagerADND.onDamageActionSingle(nil, rActor, nodeDamage);
			return;
		end
		if has(ActionDamage, "getDamageAction") then
			ActionDamage.performRoll(nil, rActor, ActionDamage.getDamageAction(nodeWeapon));
			return;
		end
		local rAction;
		if has(CharWeaponManager, "buildDamageAction") then
			rAction = CharWeaponManager.buildDamageAction(ActorManager.getCreatureNode(rActor), nodeWeapon);
		else
			local _, rDamage = CharManager.getWeaponDamageRollStructures(nodeWeapon);
			rAction = rDamage;
		end
		if has(ActionDamageD20, "performRoll") then
			ActionDamageD20.performRoll(nil, rActor, rAction);
		else
			ActionDamage.performRoll(nil, rActor, rAction);
		end
	end, function()
		return has(ActionDamage, "getDamageAction") or TableLinkActions.isSwade() or has(WeaponManagerADND, "onDamageActionSingle") or TableLinkActions.isCypher()
			or TableLinkActions.isCyberpunk()
			or ((has(CharWeaponManager, "buildDamageAction") or has(CharManager, "getWeaponDamageRollStructures"))
				and (has(ActionDamageD20, "performRoll") or has(ActionDamage, "performRoll")));
	end);

	-- A spell action in the 3.5E-style spell list (spellset.*.levels.*.spells.*.actions.*).
	TableLinkActions.registerKind("spell", function(rActor, tCmd)
		checkOwnNode(rActor, tCmd.node or "");
		SpellManager.onSpellAction(nil, findNode(tCmd), tCmd.sub);
	end, function() return has(SpellManager, "onSpellAction"); end);

	-- One action of a power/spell/feature (powers.*.actions.*): cast, attack, save, damage, heal, effect.
	TableLinkActions.registerKind("power", function(rActor, tCmd)
		checkOwnNode(rActor, tCmd.node or "");
		local nodeAction = findNode(tCmd);
		-- Older 5E cast actions carry their saving throw ("savetype") on the cast
		-- action itself; "sub = save" rolls it as a power save against the targets.
		if tCmd.sub == "save" and has(PowerManager, "getSaveActionData") and has(PowerManager, "performAction") then
			local rAction = PowerManager.getSaveActionData(nodeAction);
			if not rAction then
				return false, "this action has no saving throw";
			end
			PowerManager.performAction(nil, rActor, rAction, DB.getChild(nodeAction, "..."));
			return;
		end
		if has(PowerManager, "performPCPowerAction") then
			PowerManager.performPCPowerAction(nil, nodeAction, tCmd.sub);
		else
			PowerActionManagerCore.performAction(nil, nodeAction, { sSubRoll = tCmd.sub });
		end
	end, function() return has(PowerManager, "performPCPowerAction") or has(PowerActionManagerCore, "performAction"); end);

	-- Cast/use a whole power (5E): spends a spell slot of the chosen level
	-- (`level`; `ritual` casts without a slot), then runs all its actions.
	-- Choosing the level on the device avoids FGU's slot dialog on the host.
	TableLinkActions.registerKind("cast", function(rActor, tCmd)
		checkOwnNode(rActor, tCmd.node or "");
		local nodePower = findNode(tCmd);
		PowerManager5E.resetPower(rActor, nodePower);
		local tPowerData = PowerManager5E.buildPerformPowerData(rActor, nodePower, "default", true);
		if not tPowerData then
			-- Powers in the older action format have no cast sequence. FGU's own
			-- Use button then just posts the power to chat; we do the same, and
			-- spend the slot the player picked. They roll each action from its chips.
			local nLevel = tonumber(tCmd.level) or 0;
			if nLevel > 0 and not TableLinkActions.isTrue(tCmd.ritual) and has(PowerManager5E, "consumeSpellSlot") then
				if not PowerManager5E.consumeSpellSlot(rActor, nLevel) then
					return false, "no level " .. nLevel .. " spell slots left";
				end
			end
			if has(PowerManagerCore, "performDefaultPowerUse") then
				PowerManagerCore.performDefaultPowerUse(nodePower);
			end
			return;
		end
		if TableLinkActions.isTrue(tCmd.ritual) then
			PowerManager5E.setSpellUpcast(nodePower, -1);
			tPowerData.bSlotSelected = true;
		elseif tonumber(tCmd.level) and tPowerData.nPowerLevel > 0 then
			PowerManager5E.setSpellUpcast(nodePower, math.max(tonumber(tCmd.level) - tPowerData.nPowerLevel, 0));
			tPowerData.bSlotSelected = true;
		end
		PowerManager5E.performPowerInternal(rActor, tPowerData);
	end, function()
		return has(PowerManager5E, "buildPerformPowerData") and has(PowerManager5E, "performPowerInternal")
			and has(PowerManager5E, "setSpellUpcast") and has(PowerManager5E, "resetPower");
	end);

	-- One rollable ability parsed from an NPC's trait/action text (5E), by its
	-- position in the "actor_actions" list. Used by NPC companions and by
	-- shapeshifted forms.
	TableLinkActions.registerKind("npcpower", function(rActor, tCmd)
		checkOwnNode(rActor, tCmd.node or "");
		local nodePower = findNode(tCmd);
		local tAbilities = PowerManager.parseNPCPowerDesc(nodePower) or {};
		local tAbility = tAbilities[tonumber(tCmd.index) or 0];
		if not tAbility then
			return false, "that ability changed; refresh the sheet";
		end
		local rAction = TableLinkActions.npcAbilityToAction(rActor, nodePower, tAbility);
		if not rAction then
			return false, "FGU couldn't turn that ability into a roll";
		end
		PowerManager.performAction(nil, rActor, rAction, nodePower);
	end, function() return has(PowerManager, "parseNPCPowerDesc") and has(PowerManager, "convertParseAbilityToAction"); end);

	-- Shapeshift with the Polymorphism extension (only when it's loaded): does
	-- what its "Active" button does, so the extension handles the CT swap, HP and
	-- reverting. op = "on" (with optional form = DisplayText, filter = spell/feature) or "off".
	TableLinkActions.registerKind("shapeshift", function(rActor, tCmd)
		local nodeChar = ActorManager.getCreatureNode(rActor);
		local nodeCT = TableLinkActions.getActorCTNode(rActor);
		if not nodeChar or not nodeCT then
			return false, "add the character to the combat tracker first";
		end
		local bOn = tCmd.op ~= "off";
		if bOn then
			if (tCmd.filter or "") ~= "" then
				DB.setValue(nodeChar, "polymorphism_filter", "string", tostring(tCmd.filter));
			end
			if (tCmd.form or "") ~= "" then
				DB.setValue(nodeChar, "polymorphism_selected", "string", tostring(tCmd.form));
			end
			if DB.getValue(nodeChar, "polymorphism_selected", "") == "" then
				return false, "pick a form first";
			end
		end
		PolymorphismManager.ClearInternalFlags();
		DB.setValue(nodeChar, "polymorphism.active", "number", bOn and 1 or 0);
		PolymorphismManager.NotifyHostPolymorphismActivated(nodeCT, false, 0, not bOn);
	end, function()
		return has(PolymorphismManager, "NotifyHostPolymorphismActivated") and has(PolymorphismManager, "ClearInternalFlags");
	end);

	-- NPC skill by name and bonus ("Stealth", 6).
	TableLinkActions.registerKind("npcskill", function(rActor, tCmd)
		ActionSkill.performNPCRoll(nil, rActor, tostring(tCmd.skill or ""), tonumber(tCmd.bonus) or 0);
	end, function() return has(ActionSkill, "performNPCRoll"); end);

	-- Skill (skilllist entry). Rulesets roll skills three different ways:
	--   3.5E family (3.5E, PFRPG, SFRPG): ActionSkill.performPCRoll(draginfo, rActor, nodeSkill); skills have "label"
	--   Traveller (MGT2) style: ActionSkill.performRoll(draginfo, rActor, sName, nTotal, sCharacteristic, nCharDM)
	--   5E style: ActionSkill.performRoll(draginfo, rActor, nodeSkill)
	TableLinkActions.registerKind("skill", function(rActor, tCmd)
		checkOwnNode(rActor, tCmd.node or "");
		local nodeSkill = findNode(tCmd);
		if TableLinkActions.isSwade() then
			-- SWADE rolls the skill's die field (skills.*.skill), like its own sheet.
			local nodeDie = DB.getChild(nodeSkill, "skill") or nodeSkill;
			TraitManager.rollTrait((TableLinkActions.swadeActor(rActor)), nodeDie);
			return;
		end
		if TableLinkActions.isCypher() then
			TableLinkActions.performCypherSkill(rActor, nodeSkill);
			return;
		end
		if TableLinkActions.isCyberpunk() then
			return TableLinkCyberpunk.skill(rActor, nodeSkill);
		end
		if TableLinkActions.isOSE() then
			TableLinkActions.performOSESkill(rActor, nodeSkill);
			return;
		end
		local sStyle = TableLinkActions.getSkillStyle(nodeSkill);
		if sStyle == "pc" then
			ActionSkill.performPCRoll(nil, rActor, nodeSkill);
		elseif sStyle == "named" then
			local sName = DB.getValue(nodeSkill, "name", "");
			if sName == "" then
				sName = DB.getValue(nodeSkill, "label", "");
			end
			local sSub = DB.getValue(nodeSkill, "sublabel", "");
			if sSub ~= "" then
				sName = sName .. " (" .. sSub .. ")";
			end
			ActionSkill.performRoll(nil, rActor, sName, DB.getValue(nodeSkill, "total", 0),
				DB.getValue(nodeSkill, "characteristic", ""), DB.getValue(nodeSkill, "characteristicDM", 0));
		else
			ActionSkill.performRoll(nil, rActor, nodeSkill);
		end
	end, function()
		return has(ActionSkill, "performPCRoll") or has(ActionSkill, "performRoll") or TableLinkActions.isSwade() or TableLinkActions.isOSE()
			or TableLinkActions.isCyberpunk();
	end);

	-- Traveller (MGT2) "Misc Actions": a named roll of type Skill, Heal or Tactics.
	TableLinkActions.registerKind("miscaction", function(rActor, tCmd)
		checkOwnNode(rActor, tCmd.node or "");
		local node = findNode(tCmd);
		local sName = DB.getValue(node, "name", "");
		local nTotal = DB.getValue(node, "total", 0);
		local sType = DB.getValue(node, "action", "skill"):lower();
		if sType == "heal" and has(ActionHeal, "performRoll") then
			ActionHeal.performRoll(nil, rActor, sName, nTotal, nil, nil, false);
		elseif sType == "tactics" and has(ActionTactics, "performRoll") then
			ActionTactics.performRoll(nil, rActor, sName, nTotal, nil, nil, false);
		else
			ActionSkill.performRoll(nil, rActor, sName, nTotal, nil, nil, false);
		end
	end, function() return has(ActionTactics, "performRoll") and has(ActionSkill, "performRoll"); end);

	-- Saving throw by ability name ("dexterity").
	TableLinkActions.registerKind("save", function(rActor, tCmd)
		local sSave = tostring(tCmd.stat or "");
		if TableLinkActions.isCypher() then   -- a defense roll with that stat
			local nTraining, nAssets, nMod = CharStatManager.getDefense(rActor, sSave);
			ActionDefense.payCostAndRoll(nil, rActor, { label = capitalized(sSave), sStat = sSave,
				nTraining = nTraining, nAssets = nAssets, nModifier = nMod });
			return;
		end
		if TableLinkActions.isOSE() then   -- as the OSE sheet: d20 against the save's score
			local nScore = DB.getValue(ActorManager.getCreatureNode(rActor), "saves." .. sSave .. ".score", 0);
			RollManager.performRoll(nil, rActor, "save", { "d20" }, 0,
				oseLabel("roll_" .. sSave .. "_base", sSave:sub(1, 1):upper() .. sSave:sub(2)), tostring(nScore));
			return;
		end
		ActionSave.performRoll(nil, rActor, sSave);
	end, function() return has(ActionSave, "performRoll") or TableLinkActions.isOSE() or TableLinkActions.isCypher(); end);

	-- Ability check by ability name (ActionCheck in 5E, ActionAbility in the 3.5E
	-- family, ActionCharacteristics in Traveller: 2D + the characteristic DM).
	TableLinkActions.registerKind("check", function(rActor, tCmd)
		local sStat = tostring(tCmd.stat or "");
		if TableLinkActions.isSwade() then
			local rSW, sType, nodeActor = TableLinkActions.swadeActor(rActor);
			if (sStat == "run" or sStat == "rundie") and has(MovementManager, "rollRun") then
				MovementManager.rollRun(rSW, DB.getChild(nodeActor, "rundie")); -- running: Pace + run die
				return;
			end
			TraitManager.makeAttributeRoll(sType, nodeActor, sStat);
			return;
		end
		if TableLinkActions.isCypher() then
			ActionStat.payCostAndRoll(nil, rActor, { label = capitalized(sStat), sStat = sStat });
			return;
		end
		if TableLinkActions.isOSE() then
			TableLinkActions.performOSECheck(rActor, sStat);
			return;
		end
		if TableLinkActions.isDaggerheart() then
			TableLinkActions.performDaggerheartTrait(rActor, sStat, TableLinkActions.isTrue(tCmd.reaction));
			return;
		end
		if has(ActionCheck, "performRoll") then
			ActionCheck.performRoll(nil, rActor, sStat);
		elseif has(ActionAbility, "performRoll") then
			ActionAbility.performRoll(nil, rActor, sStat);
		else
			local nodeActor = ActorManager.getCreatureNode(rActor);
			local sShort = sStat:sub(1, 3):lower();
			local nDM = DB.getValue(nodeActor, "attributes." .. sShort .. "_mod", 0);
			ActionCharacteristics.performRoll(nil, rActor, 2, sStat, nDM, 0);
		end
	end, function()
		return has(ActionCheck, "performRoll") or has(ActionAbility, "performRoll") or has(ActionCharacteristics, "performRoll")
			or TableLinkActions.isSwade() or TableLinkActions.isDaggerheart() or TableLinkActions.isOSE()
			or TableLinkActions.isCypher();
	end);

	-- Initiative.
	TableLinkActions.registerKind("init", function(rActor, _)
		if TableLinkActions.isCypher() and has(ActionInit, "payCostAndRoll") then
			local rAction = { sStat = "speed" };
			rAction.nTraining, rAction.nAssets, rAction.nModifier = CharStatManager.getInitiative(rActor);
			ActionInit.payCostAndRoll(nil, rActor, rAction);
			return;
		end
		if TableLinkActions.isCyberpunk() then
			return TableLinkCyberpunk.init(rActor);
		end
		if not has(ActionInit, "performRoll") and TableLinkActions.isOSE() then
			RollManager.performRoll(nil, rActor, "init", { "d6" }, 0, "Initiative Roll"); -- OSE: d6, as its sheet
			return;
		end
		ActionInit.performRoll(nil, rActor);
	end, function() return has(ActionInit, "performRoll") or TableLinkActions.isOSE() or TableLinkActions.isCyberpunk(); end);

	-- Death saving throw (5E); Pathfinder 2E's recovery check while dying.
	TableLinkActions.registerKind("death", function(rActor, _)
		if TableLinkActions.isCypher() then
			ActionRecovery.performRoll(nil, rActor, {});   -- Cypher's recovery roll
			return;
		end
		if TableLinkActions.isCyberpunk() then
			return TableLinkCyberpunk.deathSave(rActor);
		end
		if has(ActionSave, "performDeathRoll") then
			ActionSave.performDeathRoll(nil, rActor);
		else
			ActionRecovery.performRoll(nil, rActor, ActorManager.getCreatureNode(rActor));
		end
	end, function() return has(ActionSave, "performDeathRoll") or has(ActionRecovery, "performRoll") or TableLinkActions.isCyberpunk(); end);

	-- Any dice expression ("2d6+3"), e.g. a generic sheet field or a dice tray.
	TableLinkActions.registerKind("dice", function(rActor, tCmd)
		local aDice, nMod = DiceManager.convertStringToDice(tostring(tCmd.expr or ""), true);
		if not aDice or #aDice == 0 then
			return false, "no dice in: " .. tostring(tCmd.expr);
		end
		local rRoll = { sType = "dice", sDesc = tostring(tCmd.desc or ""), aDice = aDice, nMod = nMod or 0 };
		ActionsManager.performAction(nil, rActor, rRoll);
	end, function() return has(DiceManager, "convertStringToDice") and has(ActionsManager, "performAction"); end);
end
