--
-- TableLinkExport: turns FGU database nodes into JSON for the companion, and
-- journals every change under the exported roots.
--
-- Tree encoding (also in docs/protocol.md):
--   intermediate node  ->  JSON object { childName: <tree>, ... }
--   value node         ->  2-element array [type, value]
--       number / string / formattedtext / token  -> plain value
--       dice              -> array of die strings, e.g. ["d6","d6"]
--       windowreference   -> [class, recordname]
--       other types       -> "" (not needed by devices)
--

local SNAPSHOT_FILE = "TableLink_snapshot.json";
local MAX_DEPTH = 8;   -- deepest exported path below a root (charsheet.id.weaponlist.id.damagelist.id.x)

local DEFAULT_ROOTS = { "charsheet", "combattracker", "partysheet" };
local WRITABLE_PREFIXES = { "charsheet.", "combattracker.list.", "combattracker.combatantgroups." };  -- the last: Savage Worlds
-- Extra roots that can be requested (items, NPCs...) but aren't change-tracked.
local EXTRA_ROOTS = { "item", "npc", "options" };

local _nSnapSeq = 0;
local _bStarted = false;

local LEAF_TYPES = {
	number = true, string = true, formattedtext = true, token = true, dice = true,
	windowreference = true, image = true, portrait = true, intvalue = true,
};

function getDefaultRoots()
	local t = {};
	for _, s in ipairs(DEFAULT_ROOTS) do table.insert(t, s); end
	return t;
end

local function startsWith(s, sPrefix)
	return s:sub(1, #sPrefix) == sPrefix;
end

local function rootOf(sPath)
	return (sPath:match("^([^%.@]+)"));
end

function isExportablePath(sPath)
	if type(sPath) ~= "string" or sPath == "" or sPath:find("%.%.") then
		return false;
	end
	local sRoot = rootOf(sPath);
	for _, s in ipairs(DEFAULT_ROOTS) do if s == sRoot then return true; end end
	for _, s in ipairs(EXTRA_ROOTS) do if s == sRoot then return true; end end
	return false;
end

function isWritablePath(sPath)
	if type(sPath) ~= "string" or sPath:find("%.%.") or sPath:find("@") then
		return false;
	end
	for _, s in ipairs(WRITABLE_PREFIXES) do
		if startsWith(sPath, s) and #sPath > #s then
			return true;
		end
	end
	return false;
end

-------------------------------------------------------------------------------
-- Serialization
-------------------------------------------------------------------------------

function encodeValue(node, sType)
	if sType == "number" or sType == "string" or sType == "formattedtext" or sType == "token" then
		local v = DB.getValue(node);
		if v == nil then
			v = (sType == "number") and 0 or "";
		end
		return { sType, v };
	elseif sType == "dice" then
		local tDice = DB.getValue(node) or {};
		local tOut = {};
		for _, vDie in ipairs(tDice) do
			if type(vDie) == "table" then
				table.insert(tOut, tostring(vDie.type or ""));
			else
				table.insert(tOut, tostring(vDie));
			end
		end
		return { sType, tOut };
	elseif sType == "windowreference" then
		local sClass, sRecord = DB.getValue(node);
		return { sType, { sClass or "", sRecord or "" } };
	end
	return { sType, "" };
end

function serialize(node, nDepth)
	if not node then
		return nil;
	end
	nDepth = nDepth or 0;
	local sType = DB.getType(node);
	if LEAF_TYPES[sType] then
		return TableLinkExport.encodeValue(node, sType);
	end
	local tOut = {};
	if nDepth > 24 then
		return tOut;
	end
	for sName, nodeChild in pairs(DB.getChildren(node)) do
		tOut[sName] = TableLinkExport.serialize(nodeChild, nDepth + 1);
	end
	return tOut;
end

-- Writes the requested subtrees to the snapshot file, then journals a
-- "snapshot" event pointing at it. A path that no longer exists is written
-- without a value (= deleted).
function snapshot(tPaths, sReason)
	_nSnapSeq = _nSnapSeq + 1;
	local tItems = {};
	for _, sPath in ipairs(tPaths) do
		local node = DB.findNode(sPath);
		local tItem = { path = sPath };
		if node then
			tItem.v = TableLinkExport.serialize(node);
		end
		table.insert(tItems, tItem);
	end
	local tDoc = { snap = _nSnapSeq, session = TableLink.getSession(), items = tItems };
	local bOK, sJSON = pcall(Utility.encodeJSON, tDoc);
	if not bOK or type(sJSON) ~= "string" then
		TableLink.log("snapshot encode failed: " .. tostring(sJSON));
		return;
	end
	local bSaved, sErr = pcall(File.saveTextFile, File.getDataFolder() .. SNAPSHOT_FILE, sJSON);
	if not bSaved then
		TableLink.log("snapshot write failed: " .. tostring(sErr));
		return;
	end
	TableLink.emit({ type = "snapshot", snap = _nSnapSeq, paths = tPaths, reason = sReason });
end

-------------------------------------------------------------------------------
-- Change tracking
-------------------------------------------------------------------------------

function start()
	if _bStarted then
		return;
	end
	_bStarted = true;
	for _, sRoot in ipairs(DEFAULT_ROOTS) do
		DB.addHandler(sRoot, "onChildAdded", TableLinkExport.onChildAdded);
		local sPath = sRoot;
		for _ = 1, MAX_DEPTH do
			sPath = sPath .. ".*";
			DB.addHandler(sPath, "onUpdate", TableLinkExport.onUpdate);
			DB.addHandler(sPath, "onChildAdded", TableLinkExport.onChildAdded);
			DB.addHandler(sPath, "onDelete", TableLinkExport.onDelete);
		end
	end
	if ChatManager and ChatManager.registerReceiveMessageCallback then
		ChatManager.registerReceiveMessageCallback(TableLinkExport.onReceiveMessage);
	end
end

-- Paths may carry a module suffix ("@Module") for records from modules; the
-- exported trees are campaign data so we skip those.
local function isTracked(sPath)
	return type(sPath) == "string" and sPath ~= "" and not sPath:find("@");
end

function onUpdate(node)
	local sType = DB.getType(node);
	if not LEAF_TYPES[sType] then
		return; -- intermediate nodes also fire when a child changes; the leaf event covers it
	end
	local sPath = DB.getPath(node);
	if not isTracked(sPath) then
		return;
	end
	TableLink.emit({ type = "set", path = sPath, v = TableLinkExport.encodeValue(node, sType) });
end

function onChildAdded(_, nodeChild)
	local sPath = DB.getPath(nodeChild);
	if not isTracked(sPath) then
		return;
	end
	TableLink.emit({ type = "add", path = sPath, v = TableLinkExport.serialize(nodeChild) });
end

function onDelete(node)
	local sPath = DB.getPath(node);
	if not isTracked(sPath) then
		return;
	end
	TableLink.emit({ type = "del", path = sPath });
end

-------------------------------------------------------------------------------
-- Chat mirror
-------------------------------------------------------------------------------

local function assetText(v)
	if type(v) == "string" then
		return v;
	end
	return "";
end

-- Dice on a chat message, in order. FGU hands messages to callbacks in more
-- than one shape (a plain list, a keyed table, entries with result/value), so
-- read whatever is there.
local function readDice(vDice)
	local tOut = {};
	if type(vDice) ~= "table" then
		return tOut;
	end
	local tKeys = {};
	for k, v in pairs(vDice) do
		if type(v) == "table" and (v.result ~= nil or v.value ~= nil or v.type ~= nil) then
			table.insert(tKeys, k);
		end
	end
	table.sort(tKeys, function(a, b)
		if type(a) == type(b) then return a < b; end
		return type(a) == "number";
	end);
	for _, k in ipairs(tKeys) do
		local vDie = vDice[k];
		local nResult = tonumber(vDie.result) or tonumber(vDie.value) or 0;
		-- Coloured dice: "gd20" -> "d20"; Cyberpunk RED names a critical's second die "g10" or "r10".
		local sType = tostring(vDie.type or ""):gsub("^[gpr]d", "d"):gsub("^%l+(%d+)$", "d%1");
		table.insert(tOut, { type = sType, result = nResult, dropped = vDie.dropped and true or nil });
	end
	return tOut;
end

-- Which fields a message has (and their types), for diagnosing chat messages
-- that look like rolls but whose dice weren't found.
local function describeFields(msg)
	local t = {};
	for k, v in pairs(msg) do
		table.insert(t, tostring(k) .. ":" .. type(v));
	end
	table.sort(t);
	return table.concat(t, ",");
end

-- Dice of recently built action messages, matched to delivered messages by
-- sender and text (result handlers often append "[HIT]", "[SUCCESS]"... before
-- delivering, so the built text is a prefix of the delivered text).
local _tRecentDice = {};
local RECENT_DICE_KEPT = 30;

function rememberMessageDice(rMessage)
	local tDice = readDice(rMessage.dice);
	if #tDice == 0 then
		return;
	end
	table.insert(_tRecentDice, {
		sender = tostring(rMessage.sender or ""),
		text = tostring(rMessage.text or ""),
		dice = tDice,
		mod = tonumber(rMessage.diemodifier) or 0,
	});
	while #_tRecentDice > RECENT_DICE_KEPT do
		table.remove(_tRecentDice, 1);
	end
end

-- Rulesets with their own chat cards (Savage Worlds) build a card, then keep
-- editing it (results appended, sender or dice changed) before sending it.
-- The card itself is remembered, so it is matched as it was finally sent.
function rememberMessageCard(rMessage)
	if type(rMessage) ~= "table" then
		return;
	end
	table.insert(_tRecentDice, { card = rMessage });
	while #_tRecentDice > RECENT_DICE_KEPT do
		table.remove(_tRecentDice, 1);
	end
end

local function takeRememberedCard(msg)
	local sSender, sText = tostring(msg.sender or ""), tostring(msg.text or "");
	for i = 1, #_tRecentDice do   -- oldest first: a roll's cards arrive in order
		local c = _tRecentDice[i].card;
		if c and tostring(c.sender or "") == sSender and tostring(c.text or "") == sText then
			local tDice = readDice(c.dice);
			if #tDice > 0 then
				table.remove(_tRecentDice, i);
				return { dice = tDice, mod = tonumber(c.diemodifier) or 0 };
			end
		end
	end
	return nil;
end

-- Rulesets can edit a message's text between creating it and sending it
-- (CoreRPG's d20 damage/heal handler strips " [MOD:...]" and " [MULT:...]"),
-- so compare texts without those parts.
local function normalizeRollText(s)
	s = tostring(s or ""):gsub("%s*%[MOD:[^%]]*%]", ""):gsub("%s*%[MULT:[^%]]*%]", "");
	return s;
end

local function firstTag(s)
	return tostring(s or ""):match("^%s*(%[[^%]]*%])") or "";
end

local function viaTag(s)
	return tostring(s or ""):match("(%[via [^%]]*%])%s*$") or "";
end

local function takeRememberedDice(msg)
	local tCard = takeRememberedCard(msg);
	if tCard then
		return tCard;
	end
	local sSender = tostring(msg.sender or "");
	local sText = normalizeRollText(msg.text);
	-- Same text (allowing for the edits above, or one being cut short)...
	for i = #_tRecentDice, 1, -1 do
		local t = _tRecentDice[i];
		local sMine = normalizeRollText(t.text);
		if t.sender == sSender and (sText:sub(1, #sMine) == sMine or sMine:sub(1, #sText) == sText) then
			table.remove(_tRecentDice, i);
			return t;
		end
	end
	-- ...or the latest roll by the same sender with the same roll type and
	-- device tag ("[HEAL] ... [via Tablet 1]").
	local sTag, sVia = firstTag(sText), viaTag(sText);
	if sTag ~= "" then
		for i = #_tRecentDice, 1, -1 do
			local t = _tRecentDice[i];
			if t.sender == sSender and firstTag(t.text) == sTag and viaTag(t.text) == sVia then
				table.remove(_tRecentDice, i);
				return t;
			end
		end
	end
	return nil;
end

-- A device tag belongs at the end, where the companion looks for it; rulesets
-- that append to a card after it was tagged (Savage Worlds: "Athletics
-- [via Tablet], [Critical Failure!]") bury it.
function moveDeviceTagToEnd(s)
	local sBefore, sTag, sAfter = tostring(s or ""):match("^(.-)%s*(%[via [^%]]*%])(.-)$");
	if not sTag or not sAfter:match("%S") then
		return s;
	end
	return sBefore .. sAfter:gsub("%s+$", "") .. " " .. sTag;
end

function encodeMessage(msg)
	local tOut = {
		sender = tostring(msg.sender or ""),
		text = TableLinkExport.moveDeviceTagToEnd(tostring(msg.text or "")),
		font = tostring(msg.font or ""),
		mode = tostring(msg.mode or ""),
		secret = msg.secret and true or false,
		icon = assetText(msg.icon),
	};
	local tDice = readDice(msg.dice);
	local nMod = tonumber(msg.diemodifier) or tonumber(msg.dicemodifier) or 0;
	if #tDice == 0 and msg.hasdice then
		local tRemembered = takeRememberedDice(msg);
		if tRemembered then
			tDice = tRemembered.dice;
			nMod = tRemembered.mod;
		end
	end
	if #tDice > 0 then
		local nTotal = nMod;
		for _, d in ipairs(tDice) do
			if not d.dropped then
				nTotal = nTotal + d.result;
			end
		end
		tOut.dice = tDice;
		tOut.mod = nMod;
		tOut.total = nTotal;
	elseif msg.hasdice or msg.dice ~= nil or msg.diemodifier ~= nil then
		tOut.fields = describeFields(msg);
	end
	if msg.sActorNode then
		tOut.actor = tostring(msg.sActorNode);
	end
	return tOut;
end

-- Some rulesets get each chat message to receive callbacks twice (seen with
-- Savage Worlds: identical copies, dice and all, back to back). A copy of the
-- message just mirrored, within the same second or the next, is dropped;
-- separate cards of one roll differ (their dice), so they all come through.
local _sLastKey, _nLastTime = nil, nil;

local function messageKey(t)
	local tParts = { t.sender, t.text, t.mode, t.font, tostring(t.secret), tostring(t.total), tostring(t.mod) };
	for _, d in ipairs(t.dice or {}) do
		table.insert(tParts, tostring(d.type) .. "=" .. tostring(d.result) .. (d.dropped and "x" or ""));
	end
	return table.concat(tParts, "");
end

local function clock()
	local bOK, n = pcall(os.time);
	return (bOK and type(n) == "number") and n or 0;
end

function onReceiveMessage(msg)
	if type(msg) ~= "table" then
		return;
	end
	local bOK, tMsg = pcall(TableLinkExport.encodeMessage, msg);
	if not bOK then
		return;
	end
	local sKey, nNow = messageKey(tMsg), clock();
	if sKey == _sLastKey and _nLastTime and nNow - _nLastTime <= 1 then
		return;
	end
	_sLastKey, _nLastTime = sKey, nNow;
	TableLink.emit({ type = "chat", msg = tMsg });
end
