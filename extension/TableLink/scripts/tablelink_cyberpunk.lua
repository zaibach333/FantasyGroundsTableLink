--
-- TableLink: Cyberpunk RED.
--
-- The ruleset's sheet builds its rolls in button and list window scripts, so
-- there are no "attack with this record" functions to call. This script reads
-- the same fields from the database, makes the same checks (ammo loaded,
-- enough rounds, smart ammo needs a scope) and calls the same CommonRolls
-- functions the sheet's buttons call; the ruleset does the rest (wounds,
-- luck, injuries, criticals, ammo).
--
-- Functions return nothing when the roll was made, or false and a reason the
-- player can read.
--

local ROLL_RANGES = { dv0to6 = true, dv7to12 = true, dv13to25 = true, throwDV = true };

-- The sheet's range buttons: distance -> its closest metre. The DVs are in the
-- weapon's fields "dv0to6"... and, for autofire, "af0to6"...
local WEAPON_RANGES = { ["0to6"] = 1, ["7to12"] = 7, ["13to25"] = 13, ["26to50"] = 26, ["51to100"] = 51,
	["101to200"] = 101, ["201to400"] = 201, ["401to800"] = 401 };

-- A Tech's specialties: sub -> { rank field, name in the ruleset's message }.
local MAKER = {
	upgrade = { "upgExpRank", "Upgrade Expertise" },
	fabricate = { "fabExpRank", "Fabrication Expertise" },
	invent = { "invExpRank", "Invention Expertise" },
};
-- Price category -> its row in the character's techDvCostList, as the sheet
-- finds them (these texts are the same in every language there).
local PRICES = { cheapDV = "Cheap/Everyday", costlyDV = "Costly", premiumDV = "Premium", expensiveDV = "Expensive",
	vExpensiveDV = "Very Expensive", luxuryDV = "Luxury", sLuxuryDV = "Super Luxury" };

-- The Interface abilities: sub -> { the ruleset's roll type, its button's text }.
local INTERFACE = {
	ice = { "encounterICE", "charsheet_class_netrunner_encounterIceBtn_ButtonCaption" },
	general = { "general", "charsheet_class_netrunner_interfaceGenBtn_ButtonCaption" },
	scanner = { "scanner", "charsheet_class_netrunner_interface1_ButtonCaption" },
	backdoor = { "backdoor", "charsheet_class_netrunner_interface2_ButtonCaption" },
	cloak = { "cloak", "charsheet_class_netrunner_interface3_ButtonCaption" },
	control = { "control", "charsheet_class_netrunner_interface4_ButtonCaption" },
	eyedee = { "eyeDee", "charsheet_class_netrunner_interface5_ButtonCaption" },
	pathfinder = { "pathfinder", "charsheet_class_netrunner_interface6_ButtonCaption" },
	slide = { "slide", "charsheet_class_netrunner_interface7_ButtonCaption" },
	virus = { "virus", "charsheet_class_netrunner_interface8_ButtonCaption" },
	zap = { "zap", "charsheet_class_netrunner_interface9_ButtonCaption" },
};

-- A rockerboy's crowds: sub -> { DV field, label field }.
local CROWDS = {
	single = { "singleDV", "singlesLabel" },
	group = { "groupDV", "groupLabel" },
	huge = { "hGroupDV", "hGroupLabel" },
};

local function has(tScript, sFn)
	if tScript == nil then
		return false;
	end
	local bOK, v = pcall(function() return tScript[sFn]; end);
	return bOK and v ~= nil;
end

function isActive()
	return has(CommonRolls, "performSkillRoll") and has(CommonRolls, "performDmgRoll") and has(EffectParser, "checkCharsheetEffects");
end

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

-- The ruleset finds skills by name without spaces, capitals and the "(x2)" of
-- skills that cost double.
function sanitize(s)
	return (tostring(s or ""):gsub("%(x2%)", ""):gsub("%s+", ""):lower());
end

local function getString(sKey, sFallback)
	local s = has(Interface, "getString") and Interface.getString(sKey) or "";
	return (s or "") ~= "" and s or sFallback;
end

local function isFlag(node, sField)
	return DB.getValue(node, sField, 0) == 1;
end

-- A skill with subskills (Language, Martial Arts...) is rolled with its best one.
function getRollableSkill(nodeSkill)
	if not isFlag(nodeSkill, "hasSubskills") then
		return nodeSkill;
	end
	local nodeBest, nBest;
	for _, node in ipairs(DB.getChildList(nodeSkill, "listSubSkillSpecifics")) do
		local n = DB.getValue(node, "skillBase", 0);
		if not nBest or n > nBest or (n == nBest and DB.getName(node) < DB.getName(nodeBest)) then
			nodeBest, nBest = node, n;
		end
	end
	return nodeBest;
end

function findSkill(nodeChar, sSkill)
	local sWanted = sanitize(sSkill);
	if sWanted == "" then
		return nil;
	end
	for _, nodeGroup in ipairs(DB.getChildList(nodeChar, "skillsCol")) do
		for _, nodeSkill in ipairs(DB.getChildList(nodeGroup, "listSkillSpecifics")) do
			if sanitize(DB.getValue(nodeSkill, "skillName", "")) == sWanted then
				return TableLinkCyberpunk.getRollableSkill(nodeSkill);
			end
			for _, nodeSub in ipairs(DB.getChildList(nodeSkill, "listSubSkillSpecifics")) do
				if sanitize(DB.getValue(nodeSub, "skillName", "")) == sWanted then
					return nodeSub;
				end
			end
		end
	end
	return nil;
end

local function rollSkillNode(nodeChar, nodeSkill, tDetails)
	CommonRolls.performSkillRoll(nil, nodeChar, DB.getValue(nodeSkill, "skillName", ""), DB.getValue(nodeSkill, "skillBase", 0), tDetails);
end

local function rollSkillNamed(nodeChar, sSkill, tDetails)
	local nodeSkill = TableLinkCyberpunk.findSkill(nodeChar, sSkill);
	if not nodeSkill then
		return false, "this character has no skill \"" .. tostring(sSkill or "") .. "\"";
	end
	rollSkillNode(nodeChar, nodeSkill, tDetails);
end

-- The sheet's target area (head, held item, leg) makes it an aimed shot.
local function isAimed(nodeChar)
	local s = DB.getValue(nodeChar, "targetArea", "");
	return s == "head" or s == "hand" or s == "leg";
end

-- performDmgRoll reads a weapon's values from its sheet window's controls.
-- Devices have no window, so this answers the same calls from the record.
function damageWindow(node)
	local function dice(sField)
		return { getDice = function()
			local aDice = {};
			local v = DB.getValue(node, sField);
			if type(v) == "table" then
				for _, d in ipairs(v) do
					table.insert(aDice, d);
				end
			end
			return aDice;
		end };
	end
	local function value(sField, default)
		return {
			getValue = function() return DB.getValue(node, sField, default); end,
			isVisible = function() return true; end,
		};
	end
	local tName = value("name", "");
	-- Devices are players: an unidentified item keeps its unidentified name.
	tName.isVisible = function() return DB.getValue(node, "isidentified", 1) ~= 0 or DB.getValue(node, "nonid_name", "") == ""; end;
	return {
		getDatabaseNode = function() return node; end,
		hasAutofired = value("hasAutofired", 0),
		dmg = dice("dmg"),
		afDamage = dice("afDamage"),
		throwDmg = dice("throwDmg"),
		name = tName,
		nonid_name = value("nonid_name", ""),
	};
end

local function hasDice(node, sField)
	local v = DB.getValue(node, sField);
	return type(v) == "table" and #v > 0;
end

local function getLoadedAmmo(nodeChar, nodeWeapon)
	local sAmmo = DB.getValue(nodeWeapon, "ammoCycler", "");
	if sAmmo == "" then
		return nil;
	end
	return DB.getChild(nodeChar, "inventorylist." .. sAmmo);
end

local function hasTargetingScope(nodeChar, nodeWeapon)
	if has(EffectParser, "checkWepHasScopeEffect") and EffectParser.checkWepHasScopeEffect(nodeWeapon) then
		return true;
	end
	local tEffects = EffectParser.checkCharsheetEffects(nodeChar) or {};
	local v = tEffects.unstackableAliases and tEffects.unstackableAliases["TargetingScope"];
	return v ~= nil and v ~= "error";
end

local function hasSmartMiss(rActor)
	return has(EffectManager, "hasCondition") and EffectManager.hasCondition(rActor, "SMARTAMMO:MISS") or false;
end

-- The DV of one of the weapon's ranges; nil if it can't shoot that far. A
-- weapon mod can have its own ranges.
local function getRangeDV(nodeWeapon, sRange, bAutofire)
	if not WEAPON_RANGES[sRange] then
		return nil;
	end
	local sField = (bAutofire and "af" or "dv") .. sRange;
	local nodeMod = has(CommonRolls, "checkForAltRange") and CommonRolls.checkForAltRange(nodeWeapon) or nil;
	local nDV = DB.getValue(nodeMod or nodeWeapon, sField, 0);
	return nDV > 0 and nDV or nil;
end

-- Why this weapon can't be fired now, or nil. The sheet shows these as pop-ups.
local function checkAmmo(rActor, nodeWeapon, bAutofire)
	if DB.getValue(nodeWeapon, "ammoCycler", "") == "" then
		return "no ammo type selected for this weapon";
	end
	local nNeeded = EffectParser.checkWepAmmoExtraEffect(nodeWeapon, bAutofire);
	if not bAutofire and hasSmartMiss(rActor) then
		nNeeded = 0;   -- the second chance of a smart round that missed
	end
	if DB.getValue(nodeWeapon, "ammo", 0) < math.max(nNeeded, 0) then
		return "not enough ammo: reload first";
	end
	return nil;
end

-------------------------------------------------------------------------------
-- Weapons and moves
-------------------------------------------------------------------------------

-- sMode: nil (a normal attack), "autofire" or "suppressive".
-- sRange: one of WEAPON_RANGES, or nil to let the ruleset measure on the map.
function attack(rActor, nodeWeapon, sMode, sRange)
	local nodeChar = ActorManager.getCreatureNode(rActor);
	local sPath = DB.getPath(nodeWeapon);
	local sSkill = DB.getValue(nodeWeapon, "weaponSkill", "");
	if DB.getValue(nodeWeapon, "gearType", "") ~= "item_ranged" then
		return rollSkillNamed(nodeChar, sSkill, { weaponPath = sPath, isAimed = isAimed(nodeChar) });
	end

	if sMode ~= "suppressive" and sanitize(sSkill) == "autofire" then
		sMode = "autofire";   -- an autofire-only weapon
	end
	if sMode == "autofire" or sMode == "suppressive" then
		if sMode == "autofire" and sanitize(sSkill) ~= "autofire" and DB.getValue(nodeWeapon, "hasAutofire", 0) <= 0 then
			return false, "this weapon has no autofire";
		end
		if sMode == "suppressive" and DB.getValue(nodeWeapon, "hasSuppFire", 0) <= 0 then
			return false, "this weapon has no suppressive fire";
		end
		local sProblem = checkAmmo(rActor, nodeWeapon, true);
		if sProblem then
			return false, sProblem;
		end
		local tDetails = { weaponPath = sPath };
		if sRange and sMode == "autofire" then
			tDetails.targetDV = getRangeDV(nodeWeapon, sRange, true);
			if not tDetails.targetDV then
				return false, "this weapon can't reach that range";
			end
		end
		tDetails[sMode == "autofire" and "isAutofire" or "isSuppFire"] = 1;
		return rollSkillNamed(nodeChar, "autofire", tDetails);
	end

	local sProblem = checkAmmo(rActor, nodeWeapon, false);
	if sProblem then
		return false, sProblem;
	end
	local tDetails = { weaponPath = sPath, isAutofire = 0, isAimed = isAimed(nodeChar) };
	if sRange then
		tDetails.targetDV = getRangeDV(nodeWeapon, sRange, false);
		tDetails.nRange = WEAPON_RANGES[sRange];
		if not tDetails.targetDV then
			return false, "this weapon can't reach that range";
		end
	end
	local nodeAmmo = getLoadedAmmo(nodeChar, nodeWeapon);
	local sAmmoEffect = nodeAmmo and DB.getValue(nodeAmmo, "pEffect", "") or "";
	if sAmmoEffect:find("SMARTAMMO", 1, true) then
		local bImproved = sAmmoEffect:lower():gsub("%s+", ""):find("smartammo[^;]*:improved") ~= nil;
		if not bImproved and not hasTargetingScope(nodeChar, nodeWeapon) then
			return false, "smart ammo needs a targeting scope";
		end
		tDetails.isSmartAmmo = 1;
		tDetails.isImpSmartAmmo = bImproved and 1 or nil;
	end
	return rollSkillNamed(nodeChar, sSkill, tDetails);
end

-- Damage of a weapon, or of one of the sheet's special actions (miscOptions).
function damage(rActor, node)
	local nodeChar = ActorManager.getCreatureNode(rActor);
	if not DB.getPath(node):find(".miscOptions.", 1, true) then
		local sField = DB.getValue(node, "hasAutofired", 0) > 0 and "afDamage" or "dmg";
		if not hasDice(node, sField) then
			return false, "this weapon has no damage dice";
		end
		CommonRolls.performDmgRoll(nil, nodeChar, TableLinkCyberpunk.damageWindow(node));
		return;
	end
	local tDetails = {
		isMisc = true,
		ignoresArmor = DB.getValue(node, "ignoresArmor", 0) > 0,
		bonusAblation = DB.getValue(node, "bonusAblation", 0),
		pEffects = DB.getValue(node, "pEffect", ""),
	};
	if isFlag(node, "isFlatDamage") then   -- damage equal to BODY (a choke, a throw)
		local tEffects = EffectParser.checkCharsheetEffects(nodeChar) or {};
		tDetails.BonusDamage = math.max(DB.getValue(nodeChar, "bodyCurrent", 0), DB.getValue(nodeChar, "bodyFrame", 0),
			tEffects.tBodyDmg and tonumber(tEffects.tBodyDmg[2]) or 0);
	else
		if not hasDice(node, "dmg") then
			return false, "this action has no damage";
		end
		tDetails.halfArmor = DB.getValue(node, "halfArmor", 0) > 0;
	end
	CommonRolls.performDmgRoll(nil, nodeChar, TableLinkCyberpunk.damageWindow(node), tDetails);
end

-- A move's effect (Grappled, Prone...), applied to the targets, or to the
-- character if the move says so.
function moveEffect(rActor, node)
	local sEffect = DB.getValue(node, "effectPattern", "");
	if sEffect == "" then
		return false, "this move has no effect";
	end
	local nAblate = tonumber(sEffect:match("^ABLATE%s*:%s*(%d+)%s*;?$"));
	if nAblate then
		ActionsManager.performAction(nil, rActor, { sType = "ablate", nMod = nAblate, sDesc = "" });
		return;
	end
	local sName = DB.getValue(node, "name", "");
	if sName ~= "" then
		sEffect = sName .. "; " .. sEffect;
	end
	ActionsManager.performAction(nil, rActor, EffectManager2.getEffectActionFor(rActor, sEffect,
		DB.getValue(node, "durNum", 0), DB.getValue(node, "durMod", "inf"):lower(), DB.getValue(node, "targeting", "")));
end

-- A move (miscOptions). sPart: nil for its skill roll, attack or the save the
-- targets make; "effect"; or "critical" for the damage of a critical injury.
function move(rActor, node, sPart)
	local nodeChar = ActorManager.getCreatureNode(rActor);
	if sPart == "effect" then
		return TableLinkCyberpunk.moveEffect(rActor, node);
	end
	if sPart == "critical" then
		CommonRolls.performDmgRoll(nil, nodeChar, TableLinkCyberpunk.damageWindow(node),
			{ isCriticalInjuryDamage = true, isMisc = true, ignoresArmor = true, bonusAblation = 0, pEffects = "" });
		return;
	end
	local nDV = DB.getValue(node, "dv", 0);
	local sDefense = DB.getValue(node, "defenseSkill", "");
	if isFlag(node, "isSave") then
		ActionsManager.performAction(nil, rActor, {
			sType = "save",
			sDesc = "[SAVE: " .. sDefense .. " vs DV " .. nDV .. "]",
			aDice = {},
			nMod = 0,
			nTarget = nDV,
		});
		return;
	end
	local sSkill = DB.getValue(node, "selectedSkill", "");
	if sSkill == "" then
		return false, "this action has no skill to roll";
	end
	return rollSkillNamed(nodeChar, sSkill, {
		actionName = DB.getValue(node, "name", ""),
		isAimed = isAimed(nodeChar),
		targetDV = nDV > 0 and nDV or nil,
		isAttack = isFlag(node, "isAttack") and true or nil,
		sDefenderSkill = sDefense,
		pEffects = DB.getValue(node, "pEffect", ""),
	});
end

-- Throwing a grenade or an object: "attack" or "damage".
function throw(rActor, sPart)
	local nodeChar = ActorManager.getCreatureNode(rActor);
	if sPart == "damage" then
		if not hasDice(nodeChar, "throwDmg") then
			return false, "set the throw damage on the sheet first";
		end
		local sAmmo = DB.getValue(nodeChar, "throwAmmoCycler", "");
		local nodeAmmo = sAmmo ~= "" and DB.getChild(nodeChar, "inventorylist." .. sAmmo) or nil;
		CommonRolls.performDmgRoll(nil, nodeChar, TableLinkCyberpunk.damageWindow(nodeChar), {
			rollSpecificType = "throw",
			throwEffects = nodeAmmo and DB.getValue(nodeAmmo, "pEffect", "") or "",
			name = nodeAmmo and DB.getValue(nodeAmmo, "name", "Object") or "Object",
		});
		return;
	end
	local sSkill = getString("skill_athletics", "Athletics");
	if isFlag(nodeChar, "isElflines") then
		sSkill = getString("skill_elo_athletics", sSkill);
	end
	local sRange = DB.getValue(nodeChar, "throwRange", "");
	return rollSkillNamed(nodeChar, sSkill, {
		isAimed = isAimed(nodeChar),
		isAttack = true,
		isThrown = true,
		targetDV = ROLL_RANGES[sRange] and DB.getValue(nodeChar, sRange) or nil,
		preDesc = "[" .. getString("charsheet_actionTables_throwBtn_ButtonCaption", "Throw") .. "]\r\n",
	});
end

-- Fills the magazine from the ammo the weapon is loaded with.
function reload(rActor, nodeWeapon)
	local nodeChar = ActorManager.getCreatureNode(rActor);
	if DB.getValue(nodeWeapon, "gearType", "") ~= "item_ranged" then
		return false, "this weapon uses no ammo";
	end
	local nClip = DB.getValue(nodeWeapon, "magSize", 0);
	for _, nodeMod in ipairs(DB.getChildList(nodeWeapon, "weaponMods")) do
		if DB.getValue(nodeMod, "attType", "") == "multiammo" then
			return false, "this weapon has several magazines: reload it on the FGU sheet";
		end
		nClip = math.max(nClip, DB.getValue(nodeMod, "magAtt", 0));
	end
	local nAmmo = math.max(DB.getValue(nodeWeapon, "ammo", 0), 0);
	if nAmmo >= nClip then
		return false, "the magazine is already full";
	end
	local nodeAmmo = getLoadedAmmo(nodeChar, nodeWeapon);
	if not nodeAmmo then
		return false, "no ammo type selected for this weapon";
	end
	local nAdd = nClip - nAmmo;
	if not isFlag(nodeWeapon, "isVehicle") then   -- vehicle weapons don't use up the character's ammo
		local nLeft = DB.getValue(nodeAmmo, "count", 0);
		if nLeft <= 0 then
			return false, "no " .. DB.getValue(nodeAmmo, "name", "ammo") .. " rounds left";
		end
		nAdd = math.min(nAdd, nLeft);
		DB.setValue(nodeAmmo, "count", "number", nLeft - nAdd);
	end
	DB.setValue(nodeWeapon, "ammo", "number", nAmmo + nAdd);
end

-- Loads another kind of ammo (sAmmo: its inventory record's name, "" for none).
-- The rounds still in the weapon go back to the ammo they came from, before the
-- change: an open sheet does the same when it sees it, and finds 0 to return.
-- Without a weapon: what's thrown, where a grenade sets the throw damage.
function loadAmmo(rActor, nodeWeapon, sAmmo)
	local nodeChar = ActorManager.getCreatureNode(rActor);
	sAmmo = tostring(sAmmo or "");
	local nodeAmmo = sAmmo ~= "" and not sAmmo:find(".", 1, true) and DB.getChild(nodeChar, "inventorylist." .. sAmmo) or nil;
	if sAmmo ~= "" and DB.getValue(nodeAmmo, "gearType", "") ~= "item_ammo" then
		return false, "that isn't ammo this character carries";
	end
	if not nodeWeapon then
		DB.setValue(nodeChar, "throwAmmoCycler", "string", sAmmo);
		local bGrenade = nodeAmmo and DB.getValue(nodeAmmo, "pEffect", ""):lower():find("explosives", 1, true) ~= nil;
		DB.setValue(nodeChar, "throwDmg", "dice", bGrenade and { "d6", "d6", "d6", "d6", "d6", "d6" } or {});
		return;
	end
	for _, nodeMod in ipairs(DB.getChildList(nodeWeapon, "weaponMods")) do
		if DB.getValue(nodeMod, "attType", "") == "multiammo" then
			return false, "this weapon has several magazines: change its ammo on the FGU sheet";
		end
	end
	if DB.getValue(nodeWeapon, "ammoCycler", "") == sAmmo then
		return;
	end
	local nodeOld = getLoadedAmmo(nodeChar, nodeWeapon);
	if nodeOld and not isFlag(nodeWeapon, "isVehicle") then
		DB.setValue(nodeOld, "count", "number", DB.getValue(nodeOld, "count", 0) + math.max(DB.getValue(nodeWeapon, "ammo", 0), 0));
	end
	DB.setValue(nodeWeapon, "ammo", "number", 0);
	DB.setValue(nodeWeapon, "ammoCycler", "string", sAmmo);
end

-------------------------------------------------------------------------------
-- The character
-------------------------------------------------------------------------------

function skill(rActor, node)
	local nodeSkill = TableLinkCyberpunk.getRollableSkill(node);
	if not nodeSkill then
		return false, "add a subskill on the sheet first";
	end
	rollSkillNode(ActorManager.getCreatureNode(rActor), nodeSkill);
end

function init(rActor)
	local nodeChar = ActorManager.getCreatureNode(rActor);
	local tEffects;
	if ActorManager.isPC(rActor) then
		tEffects = EffectParser.checkCharsheetEffects(nodeChar);
	end
	CommonRolls.performInitRoll(nil, nodeChar, tEffects);
end

function deathSave(rActor)
	CommonRolls.performDeathSave(nil, ActorManager.getCreatureNode(rActor));
end

-- Reputation: does someone know them? Or a facedown, COOL + reputation.
function reputation(rActor, sPart)
	CommonRolls.performRepRoll(nil, ActorManager.getCreatureNode(rActor), rActor, sPart == "facedown");
end

-- Spends LUCK points on the next check, like the sheet's Apply Luck window.
-- Points set aside earlier go back first, so a changed mind loses nothing.
function luck(rActor, nAmount)
	local nodeChar = ActorManager.getCreatureNode(rActor);
	local nAvailable = DB.getValue(nodeChar, "luckCurrent", 0) + DB.getValue(nodeChar, "luckBonus", 0);
	nAmount = math.floor(tonumber(nAmount) or 0);
	if nAmount < 0 then
		return false, "can't spend less than 0 LUCK";
	end
	if nAmount > nAvailable then
		return false, "only " .. nAvailable .. " LUCK left";
	end
	DB.setValue(nodeChar, "luckBonus", "number", nAmount);
	DB.setValue(nodeChar, "luckCurrent", "number", nAvailable - nAmount);
end

-------------------------------------------------------------------------------
-- Role abilities
-------------------------------------------------------------------------------

-- node: the role (classes.*), one of its custom abilities (classes.*.abilities.*)
-- or a program in its cyberdeck (classes.*.linkedCyberdeck.programsHardware.*).
-- sPart: which of the role's buttons. sSkill: for a Tech's field expertise,
-- the tech skill to roll.
function role(rActor, node, sPart, sSkill)
	local nodeChar = ActorManager.getCreatureNode(rActor);
	local sClassPath, sRest = DB.getPath(node):match("^(.*%.classes%.[^%.]+)(.*)$");
	if not sClassPath then
		return false, "that isn't a role ability";
	end
	local nodeClass = DB.findNode(sClassPath);
	sPart = tostring(sPart or "");
	if sRest:match("%.programsHardware%.[^%.]+$") then
		return TableLinkCyberpunk.program(nodeChar, nodeClass, node, sPart);
	end
	if sRest:match("^%.abilities%.[^%.]+$") then
		local nRank = DB.getValue(nodeClass, "rank", 0);
		if isFlag(node, "canAlloc") then
			nRank = math.min(DB.getValue(node, "ranksCur", 0), DB.getValue(node, "ranksMax", 0) - DB.getValue(node, "rankOver", 0));
		end
		CommonRolls.performClassRoll(nil, nodeChar, node, {
			customRollName = DB.getValue(node, "name", ""),
			sSkill = DB.getValue(node, "skill", ""),
			nRollUnder = DB.getValue(node, "rollUnder", 0),
			rank = nRank,
		}, "class_custom");
		return;
	end

	local sClass = DB.getValue(nodeClass, "classType", "");
	local tDetails;
	if sClass == "class_rockerboy" and CROWDS[sPart] then
		tDetails = { targetDV = DB.getValue(nodeClass, CROWDS[sPart][1], 0), rollSpecificType = CROWDS[sPart][2] };
	elseif sClass == "class_netrunner" and sPart == "zapdamage" then
		if not hasDice(nodeClass, "zapDmg") then
			return false, "Zap has no damage dice on the sheet";
		end
		CommonRolls.performDmgRoll(nil, nodeChar, TableLinkCyberpunk.damageWindow(nodeClass), { isNetDmg = true, rollSpecificType = "zap" });
		return;
	elseif sClass == "class_netrunner" and INTERFACE[sPart] then
		tDetails = { rollSpecificType = INTERFACE[sPart][1], actionName = getString(INTERFACE[sPart][2], INTERFACE[sPart][1]) };
	elseif sClass == "class_tech" and (sPart == "field" or MAKER[sPart]) then
		local nField = DB.getValue(nodeClass, "fieldExpRank", 0);
		if sPart ~= "field" then
			sSkill = DB.getValue(nodeClass, "repairSkill", "");
			if sSkill == "" then
				sSkill = "airvehicletech";   -- the sheet's default
			end
		end
		local nodeSkill = TableLinkCyberpunk.findSkill(nodeChar, sSkill);
		if not nodeSkill then
			return false, "this character has no skill \"" .. tostring(sSkill or "") .. "\"";
		end
		tDetails = { SanitizedSkill = sanitize(sSkill), fieldExpMod = isFlag(nodeClass, "fieldExpActive") and nField or 0 };
		if sPart == "field" then
			tDetails.techAbilityRank = nField;
			tDetails.techSkill = DB.getValue(nodeSkill, "skillName", "");
		else
			tDetails.techAbilityRank = DB.getValue(nodeClass, MAKER[sPart][1], 0);
			tDetails.techExpertise = MAKER[sPart][2];
			local sPrice = DB.getValue(nodeClass, "priceCat", "");
			sPrice = PRICES[sPrice ~= "" and sPrice or "cheapDV"];
			for _, nodeCost in ipairs(DB.getChildList(nodeClass, "techDvCostList")) do
				if DB.getValue(nodeCost, "cost", "") == sPrice then
					tDetails.targetDV = DB.getValue(nodeCost, "dv", 0);
				end
			end
		end
	elseif sClass == "class_medtech" and sPart == "surgery" then
		tDetails = { isSurgery = true, skillInfo = {
			getString("charsheet_class_medtech_surgeryLabel_LabelCaption", "Surgery"), DB.getValue(nodeClass, "surgerySkillBase", 0) } };
	elseif sClass == "class_medtech" and (sPart == "medtech" or sPart == "synthesis") then
		tDetails = { isSurgery = false, skillInfo = {
			getString("charsheet_class_medtech_medTechLabel_LabelCaption", "Medical Tech"), DB.getValue(nodeClass, "medTechSkillBase", 0) } };
		if sPart == "synthesis" then
			tDetails.isSynthesis = true;
			tDetails.targetDV = DB.getValue(nodeClass, "synthDV", 0);
		end
	elseif sClass == "class_media" and sPart == "passive" then
		tDetails = { mediaRollType = "passive" };
	elseif sClass == "class_media" and sPart == "active" then
		local sRumor = DB.getValue(nodeClass, "rumorSkill", "");
		if not TableLinkCyberpunk.findSkill(nodeChar, sRumor) then
			return false, "choose the skill for rumors on the FGU sheet first";
		end
		tDetails = { mediaRollType = "active", SanitizedSkill = sanitize(sRumor) };
	elseif sClass == "class_media" and sPart == "believability" then
		tDetails = { mediaRollType = "believability", targetDV = DB.getValue(nodeClass, "believability", 0) };
	elseif sClass == "class_fixer" and sPart == "haggle" then
		tDetails = nil;   -- the sheet passes none
	elseif sClass == "class_lawman" and sPart == "backup" then
		tDetails = { targetDV = DB.getValue(nodeClass, "rank", 0), rollSpecificType = "call" };
	else
		return false, "this role has no such roll";
	end
	CommonRolls.performClassRoll(nil, nodeChar, nodeClass, tDetails);
end

-- A program in the cyberdeck: attack (or quickhack), or its damage.
function program(nodeChar, nodeClass, node, sPart)
	local sType = DB.getValue(node, "classType", "");
	if sPart == "damage" then
		local sField = DB.getValue(node, "targetSel", "") == "blackIce" and "iceDmg" or "dmg";
		if not hasDice(node, sField) then
			return false, "this program has no damage";
		end
		CommonRolls.performDmgRoll(nil, nodeChar, TableLinkCyberpunk.damageWindow(node), { isNetDmg = true, rollSpecificType = "attacker" });
		return;
	end
	local tWindow = TableLinkCyberpunk.damageWindow(node);
	local sName = tWindow.name.isVisible() and tWindow.name.getValue() or tWindow.nonid_name.getValue();
	if sType == "quickhack" then
		CommonRolls.performClassRoll(nil, nodeChar, nodeClass,
			{ targetDV = DB.getValue(node, "quickDv", 0), actionName = sName, rollSpecificType = "quickhack" });
	elseif sType == "anti_personnel" or sType == "anti_program" then
		CommonRolls.performClassRoll(nil, nodeChar, nodeClass,
			{ rollSpecificType = "attack", actionName = sName, attackBonus = DB.getValue(node, "atk", 0), classType = sType });
	else
		return false, "this program has nothing to roll";
	end
end

-------------------------------------------------------------------------------
-- Action kinds only Cyberpunk has. The shared ones (attack, damage, skill,
-- init, death) are in tablelink_actions.lua and come here.
-------------------------------------------------------------------------------

function registerKinds()
	local function own(fn)
		return function(rActor, tCmd)
			return fn(rActor, TableLinkActions.getOwnNode(rActor, tCmd), tCmd.sub, tCmd.skill);
		end;
	end
	local function register(sKind, fn)
		TableLinkActions.registerKind(sKind, fn, TableLinkCyberpunk.isActive);
	end
	register("cprmove", own(TableLinkCyberpunk.move));
	register("cprrole", own(TableLinkCyberpunk.role));
	register("reload", own(TableLinkCyberpunk.reload));
	register("loadammo", function(rActor, tCmd)
		local nodeWeapon = (tCmd.node or "") ~= "" and TableLinkActions.getOwnNode(rActor, tCmd) or nil;
		return TableLinkCyberpunk.loadAmmo(rActor, nodeWeapon, tCmd.value);
	end);
	register("throw", function(rActor, tCmd) return TableLinkCyberpunk.throw(rActor, tCmd.sub); end);
	register("reputation", function(rActor, tCmd) return TableLinkCyberpunk.reputation(rActor, tCmd.sub); end);
	register("luck", function(rActor, tCmd) return TableLinkCyberpunk.luck(rActor, tCmd.value); end);
end
