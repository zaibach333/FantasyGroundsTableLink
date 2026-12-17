--
-- TableLink: connects player devices at a physical table to the host's FGU.
--
-- The TableLink Companion app (host PC) talks to the devices over the LAN and
-- to this extension through two JSON files in the FG data folder
-- (see docs/protocol.md):
--
--   TableLink_inbox.json     companion -> FGU   commands (perform an action, set a value, chat...)
--   TableLink_outbox.json    FGU -> companion   event journal (DB changes, chat, acks, RR prompts)
--   TableLink_snapshot.json  FGU -> companion   full copies of requested DB subtrees
--
-- FGU's Lua has no sockets, timers or file watchers. The companion writes the
-- inbox and then taps Shift while FGU is the foreground window; we poll the
-- inbox on the global onShift/onControl/onAlt input events (same approach as
-- the PixelsFGU extension). As a fallback, tablelink_wake.lua also checks it
-- when other things wake FGU's Lua (GM activity, a ping/pong tick with
-- connected FGU players). Outgoing data needs no nudge: DB handlers and chat
-- callbacks run inside FGU and write the outbox immediately.
--
-- Host only. On clients the extension only answers the tick's pings.
--

local INBOX_FILE = "TableLink_inbox.json";
local OUTBOX_FILE = "TableLink_outbox.json";
local FORMAT_VERSION = 1;
local EXTENSION_VERSION = "0.4.10";   -- same as extension.xml (tools/check_version.py checks)
local MAX_EVENTS = 400;              -- events kept in the outbox journal
local COMPANION_STALE_SECONDS = 60;  -- companion heartbeats every 15s

local _bActive = false;
local _sSession = nil;          -- our session id (new each time FGU loads the campaign)
local _sInboxSession = nil;     -- companion session id
local _sVersionChecked = nil;   -- companion session whose version we checked
local _nLastCmdSeq = 0;
local _nEventSeq = 0;
local _tEventJSON = {};         -- encoded events, oldest first
local _nWakeups = 0;
local _nPollErrors = 0;
local _nCommands = 0;
local _nBatch = 0;              -- >0 while handling a batch of commands
local _bDirty = false;
local _bPolling = false;
local _bCompanionUp = false;    -- the last inbox read found a running companion

local _tHandlers = {};

-------------------------------------------------------------------------------
-- Init
-------------------------------------------------------------------------------

function onInit()
	if not (Session and Session.IsHost) then
		return;
	end
	if not (Comm and Comm.registerSlashHandler and Utility and Utility.encodeJSON and File and File.saveTextFile) then
		Debug.console("[TableLink] Required FGU APIs missing; TableLink is disabled.");
		return;
	end
	Comm.registerSlashHandler("tablelink", TableLink.onSlashCommand, "[status|resync|reset]");
	Input.addEventHandler("onShift", TableLink.onWakeup);
	Input.addEventHandler("onControl", TableLink.onWakeup);
	Input.addEventHandler("onAlt", TableLink.onWakeup);

	TableLink.registerCommand("ping", function() return true; end);
	TableLink.registerCommand("snapshot", TableLink.cmdSnapshot);
	TableLink.registerCommand("set_value", TableLink.cmdSetValue);
	TableLink.registerCommand("perform", TableLinkActions.cmdPerform);
	TableLink.registerCommand("set_targets", TableLinkActions.cmdSetTargets);
	TableLink.registerCommand("chat", TableLinkActions.cmdChat);
	TableLink.registerCommand("rr_roll", TableLinkRR.cmdRoll);
	TableLink.registerCommand("rr_list", TableLinkRR.cmdList);
	TableLink.registerCommand("rr_fill", TableLinkRR.cmdFill);
	TableLink.registerCommand("take_item", TableLinkActions.cmdTakeItem);
	TableLink.registerCommand("library_index", TableLinkLibrary.cmdIndex);
	TableLink.registerCommand("library_record", TableLinkLibrary.cmdRecord);
	TableLink.registerCommand("library_add", TableLinkLibrary.cmdAdd);
	TableLink.registerCommand("actor_actions", TableLinkActions.cmdActorActions);
	TableLink.registerCommand("action_texts", TableLinkActions.cmdActionTexts);
	TableLink.registerCommand("shape_info", TableLinkActions.cmdShapeInfo);
end

function onTabletopInit()
	if not (Session and Session.IsHost) or not TableLink.hasApis() then
		return;
	end
	_sSession = TableLink.newSessionId();
	_bActive = true;

	TableLinkExport.start();
	TableLinkActions.start();
	TableLinkRR.start();
	TableLinkLibrary.start();
	TableLink.wake("start");

	-- Baseline: commands already in the inbox from before this session are skipped.
	TableLink.beginBatch();
	TableLink.emit({ type = "hello", ruleset = TableLink.getRuleset(), version = FORMAT_VERSION,
		campaign = TableLink.getCampaignName(), kinds = TableLinkActions.getSupportedKinds() });
	TableLinkExport.snapshot(TableLinkExport.getDefaultRoots(), "startup");
	TableLink.safePoll();
	TableLink.endBatch();
end

function hasApis()
	return Comm and Comm.registerSlashHandler and Utility and Utility.encodeJSON and Utility.decodeJSON
		and File and File.saveTextFile and File.openTextFile and DB and DB.addHandler;
end

function isActive()
	return _bActive;
end

function log(s)
	Debug.console("[TableLink] " .. s);
end

function getRuleset()
	if Interface and Interface.getRuleset then
		local bOK, s = pcall(Interface.getRuleset);
		if bOK and type(s) == "string" then
			return s;
		end
	end
	return "";
end

-- The campaign folder name, if this FGU version exposes it (the companion
-- uses it to find character portraits; it can also work it out itself).
function getCampaignName()
	local bOK, s = pcall(function() return Session.CampaignName; end);
	if bOK and type(s) == "string" then
		return s;
	end
	return "";
end

-- This campaign's own id, made once and kept in FGU's per-campaign registry.
-- Character paths (charsheet.id-00001) repeat in every campaign; the companion
-- and the devices use this to tell them apart. "" if there is no registry.
function getCampaignId()
	if type(CampaignRegistry) ~= "table" then
		return "";
	end
	if type(CampaignRegistry.tablelinkid) ~= "string" or CampaignRegistry.tablelinkid == "" then
		CampaignRegistry.tablelinkid = TableLink.newSessionId();
	end
	return CampaignRegistry.tablelinkid;
end

function newSessionId()
	local nTime = 0;
	pcall(function() nTime = os.time(); end);
	local tParts = { tostring(nTime) };
	for _ = 1, 4 do
		table.insert(tParts, string.format("%04x", math.random(0, 65535)));
	end
	return table.concat(tParts, "-");
end

function getSession()
	return _sSession;
end

-------------------------------------------------------------------------------
-- Outbox: an append-only event journal (we keep the newest MAX_EVENTS).
-- The companion tracks `seq`; if it falls behind the journal it asks for a
-- fresh snapshot.
-------------------------------------------------------------------------------

function emit(tEvent)
	if not _bActive then
		return nil;
	end
	_nEventSeq = _nEventSeq + 1;
	tEvent.seq = _nEventSeq;
	local bOK, sJSON = pcall(Utility.encodeJSON, tEvent);
	if not bOK or type(sJSON) ~= "string" then
		TableLink.log("could not encode event " .. tostring(tEvent.type) .. ": " .. tostring(sJSON));
		return nil;
	end
	table.insert(_tEventJSON, sJSON);
	while #_tEventJSON > MAX_EVENTS do
		table.remove(_tEventJSON, 1);
	end
	TableLink.flush();
	return _nEventSeq;
end

function beginBatch()
	_nBatch = _nBatch + 1;
end

function endBatch()
	_nBatch = math.max(0, _nBatch - 1);
	if _nBatch == 0 and _bDirty then
		TableLink.flush();
	end
end

local _sKindsJSON = nil;
-- Built by hand: FGU's Utility.encodeJSON writes a bare Lua list as an
-- object ({"1":"attack",...}), not a JSON array.
function getKindsJSON()
	if not _sKindsJSON then
		local tParts = {};
		for _, s in ipairs(TableLinkActions.getSupportedKinds() or {}) do
			s = tostring(s);
			if s:match("^[%w_]+$") then
				table.insert(tParts, '"' .. s .. '"');
			end
		end
		_sKindsJSON = "[" .. table.concat(tParts, ",") .. "]";
	end
	return _sKindsJSON;
end

function flush()
	if _nBatch > 0 then
		_bDirty = true;
		return;
	end
	_bDirty = false;
	-- The campaign and the supported action kinds go in every write (not just the one-off "hello"
	-- event, which can scroll out of the journal before a companion reads it).
	local sOut = string.format(
		'{"version":%d,"session":"%s","wakeups":%d,"lastseq":%d,"commandseq":%d,"inboxsession":"%s","ruleset":"%s","campaign":"%s","campaignid":"%s","kinds":%s,"events":[%s]}',
		FORMAT_VERSION, _sSession or "", _nWakeups, _nEventSeq, _nLastCmdSeq,
		(tostring(_sInboxSession or ""):gsub('[^%w%-]', '')),
		(TableLink.getRuleset():gsub('[^%w%s%._%-]', '')),
		(TableLink.getCampaignName():gsub('%c', ''):gsub('[\\"]', '\\%0')),
		(TableLink.getCampaignId():gsub('[^%w%-]', '')), TableLink.getKindsJSON(), table.concat(_tEventJSON, ","));
	local bOK, sErr = pcall(File.saveTextFile, File.getDataFolder() .. OUTBOX_FILE, sOut);
	if not bOK then
		TableLink.log("outbox write failed: " .. tostring(sErr));
	end
end

-------------------------------------------------------------------------------
-- Inbox
-------------------------------------------------------------------------------

-- True while Shift, Ctrl or Alt is held. FGU reads these while performing
-- actions (Shift on a damage roll = critical, for example), so device
-- commands must never run while one is down.
function isModifierHeld()
	local function pressed(fn)
		if type(fn) ~= "function" then
			return false;
		end
		local bOK, b = pcall(fn);
		return bOK and b == true;
	end
	return pressed(Input and Input.isShiftPressed) or pressed(Input and Input.isControlPressed)
		or pressed(Input and Input.isAltPressed);
end

-- The companion wakes us with a modifier key tap (onShift/onControl/onAlt
-- fire on press and on release). Commands run on the release, when no
-- modifier is held, so FGU sees a plain click: otherwise every damage roll
-- from a device would be a Shift-click critical. If the GM is holding a
-- modifier, the commands wait until it's let go.
function onWakeup()
	if not _bActive then
		return;
	end
	_nWakeups = _nWakeups + 1;
	TableLink.beginBatch();
	if not TableLink.isModifierHeld() then
		TableLink.safePoll();
	end
	_bDirty = true; -- the wake-up count changed; the companion uses it to confirm its nudge
	TableLink.endBatch();
	TableLink.wake("kick");
end

-- Calls into tablelink_wake.lua, which is optional: if it failed to load,
-- the Shift nudge still works.
function wake(sFn)
	local fn = TableLinkWake and TableLinkWake[sFn];
	if type(fn) == "function" then
		pcall(fn);
	end
end

-- Something other than the nudge woke FGU's Lua (tablelink_wake.lua). Not
-- counted as a wake-up: that count confirms the companion's nudge.
function onFallbackWake()
	if not _bActive or _bPolling or TableLink.isModifierHeld() then
		return;
	end
	TableLink.beginBatch();
	TableLink.safePoll();
	TableLink.endBatch();
end

function isCompanionUp()
	return _bCompanionUp;
end

function readInbox()
	local bOK, sContents = pcall(File.openTextFile, File.getDataFolder() .. INBOX_FILE);
	if not bOK or type(sContents) ~= "string" or sContents == "" then
		return nil;
	end
	local bDecoded, tDoc = pcall(Utility.decodeJSON, sContents);
	if not bDecoded or type(tDoc) ~= "table" then
		return nil;
	end
	return tDoc;
end

function isCompanionRunning(tDoc)
	if not tDoc or tDoc.running == false then
		return false;
	end
	local bOK, nNow = pcall(function() return os.time(); end);
	local nUpdated = tonumber(tDoc.updated);
	if bOK and type(nNow) == "number" and nUpdated then
		return (nNow - nUpdated) < COMPANION_STALE_SECONDS;
	end
	return true;
end

function safePoll()
	if _bPolling then
		return 0;   -- e.g. a command's chat message woke the fallback mid-poll
	end
	_bPolling = true;
	local bOK, vResult = pcall(TableLink.poll);
	_bPolling = false;
	if not bOK then
		_nPollErrors = _nPollErrors + 1;
		TableLink.log("poll error: " .. tostring(vResult));
		return 0;
	end
	return vResult;
end

function poll()
	local tDoc = TableLink.readInbox();
	_bCompanionUp = TableLink.isCompanionRunning(tDoc);
	if not tDoc then
		return 0;
	end
	TableLink.checkCompanionVersion(tDoc);
	local bFirstRead = false;
	if tDoc.session ~= _sInboxSession then
		-- New companion session: its sequence numbers start again. On our very
		-- first read we skip commands that are already old, so an attack queued
		-- while FGU was closed isn't replayed, but a companion that was started
		-- just before FGU still gets its sync request through.
		bFirstRead = (_sInboxSession == nil);
		_sInboxSession = tDoc.session;
		_nLastCmdSeq = 0;
	end
	local nHandled = 0;
	for _, tCmd in ipairs(tDoc.commands or {}) do
		local nSeq = tonumber(tCmd.seq) or 0;
		if nSeq > _nLastCmdSeq then
			_nLastCmdSeq = nSeq;
			if not (bFirstRead and TableLink.isStaleCommand(tCmd)) then
				TableLink.dispatch(tCmd);
				nHandled = nHandled + 1;
			end
		end
	end
	return nHandled;
end

-- True when version string a is older than b ("0.1.9" < "0.2.0").
function isOlderVersion(a, b)
	local tA, tB = {}, {};
	for s in tostring(a or ""):gmatch("%d+") do table.insert(tA, tonumber(s)); end
	for s in tostring(b or ""):gmatch("%d+") do table.insert(tB, tonumber(s)); end
	for i = 1, math.max(#tA, #tB) do
		local nA, nB = tA[i] or 0, tB[i] or 0;
		if nA ~= nB then
			return nA < nB;
		end
	end
	return false;
end

-- Once per companion run (at load, or when it starts later): remind the GM in
-- chat when the companion is older than this extension.
function checkCompanionVersion(tDoc)
	if not TableLink.isCompanionRunning(tDoc) or tDoc.session == _sVersionChecked then
		return;
	end
	_sVersionChecked = tDoc.session;
	local sVersion = type(tDoc.companion) == "string" and tDoc.companion or "";
	if sVersion ~= "" and not TableLink.isOlderVersion(sVersion, EXTENSION_VERSION) then
		return;
	end
	local sMsg = string.format("[TableLink] The FGUTableLink-Companion running on this computer is %s, "
		.. "but this extension is version %s. Please update the companion (and the player app) "
		.. "from the same release, or some features won't work.",
		sVersion ~= "" and ("version " .. sVersion) or "an older version", EXTENSION_VERSION);
	pcall(ChatManager.SystemMessage, sMsg);
end

local STALE_COMMAND_SECONDS = 30;

function isStaleCommand(tCmd)
	local bOK, nNow = pcall(function() return os.time(); end);
	local nTime = tonumber(tCmd.time);
	if bOK and type(nNow) == "number" and nTime then
		return (nNow - nTime) > STALE_COMMAND_SECONDS;
	end
	return true;
end

-------------------------------------------------------------------------------
-- Commands
-------------------------------------------------------------------------------

function registerCommand(sType, fn)
	_tHandlers[sType] = fn;
end

function dispatch(tCmd)
	_nCommands = _nCommands + 1;
	local fn = _tHandlers[tCmd.type or ""];
	local bOK, vResult, sErr;
	if not fn then
		bOK, vResult, sErr = true, false, "unknown command: " .. tostring(tCmd.type);
	else
		bOK, vResult, sErr = pcall(fn, tCmd);
	end
	local tAck = { type = "ack", id = tCmd.id, cmd = tCmd.type };
	if not bOK then
		tAck.ok = false;
		tAck.error = tostring(vResult);
		TableLink.log("command " .. tostring(tCmd.type) .. " failed: " .. tostring(vResult));
	elseif vResult == false then
		tAck.ok = false;
		tAck.error = sErr or "failed";
	else
		tAck.ok = true;
	end
	TableLink.emit(tAck);
end

function cmdSnapshot(tCmd)
	local tPaths = {};
	for _, sPath in ipairs(tCmd.paths or {}) do
		if TableLinkExport.isExportablePath(sPath) then
			table.insert(tPaths, sPath);
		end
	end
	if #tPaths == 0 then
		tPaths = TableLinkExport.getDefaultRoots();
	end
	TableLinkExport.snapshot(tPaths, tCmd.reason or "requested");
	return true;
end

local VALUE_TYPES = { number = true, string = true, formattedtext = true };

-- Edits from a device. The companion checks the device owns the record; here
-- we only allow plain values inside the exported trees.
function cmdSetValue(tCmd)
	local sPath = tCmd.path or "";
	local sType = tCmd.vtype or "";
	if not TableLinkExport.isWritablePath(sPath) then
		return false, "path not writable: " .. sPath;
	end
	if not VALUE_TYPES[sType] then
		return false, "value type not writable: " .. sType;
	end
	local vValue = tCmd.value;
	if sType == "number" then
		vValue = tonumber(vValue) or 0;
	else
		vValue = tostring(vValue or "");
	end
	local sExisting = DB.getType(sPath);
	if sExisting and sExisting ~= "" and sExisting ~= sType then
		return false, "type mismatch: " .. sPath .. " is " .. tostring(sExisting);
	end
	DB.setValue(sPath, sType, vValue);
	return true;
end

-------------------------------------------------------------------------------
-- Slash command
-------------------------------------------------------------------------------

function onSlashCommand(_, sParams)
	local sCmd = StringManager.trim(sParams or ""):lower();
	if sCmd == "resync" then
		TableLinkExport.snapshot(TableLinkExport.getDefaultRoots(), "resync");
		ChatManager.SystemMessage("[TableLink] Sent a full resync to the companion.");
	elseif sCmd == "reset" then
		_sInboxSession = nil;
		_nLastCmdSeq = 0;
		ChatManager.SystemMessage("[TableLink] Reset.");
	else
		TableLink.showStatus();
	end
end

function showStatus()
	local tDoc = TableLink.readInbox();
	local tLines = {
		"[TableLink] " .. (_bActive and "Active" or "Inactive") .. " (ruleset " .. TableLink.getRuleset() .. ")",
		"Wake-ups: " .. _nWakeups .. ", commands: " .. _nCommands .. ", poll errors: " .. _nPollErrors .. ", events: " .. _nEventSeq,
	};
	if not tDoc then
		table.insert(tLines, "Companion not detected (no " .. INBOX_FILE .. " in the data folder).");
	else
		table.insert(tLines, "Companion " .. (TableLink.isCompanionRunning(tDoc) and "running" or "NOT running"));
		for _, tDevice in ipairs(tDoc.devices or {}) do
			table.insert(tLines, string.format("  %s: %s", tostring(tDevice.name), tostring(tDevice.actors or "")));
		end
	end
	if TableLinkWake and TableLinkWake.describe then
		table.insert(tLines, TableLinkWake.describe());
	end
	table.insert(tLines, "Supported actions: " .. TableLinkActions.describeSupport());
	ChatManager.SystemMessage(table.concat(tLines, "\n"));
end
