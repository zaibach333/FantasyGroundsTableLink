--
-- TableLink wake-ups besides the Shift nudge.
--
-- FGU's Lua has no timers: it only runs when something happens. The
-- companion's Shift tap is the main wake-up, but it only reaches FGU while
-- FGU is the active window. As a fallback, the inbox is also checked (at
-- most once a second) whenever FGU's Lua runs for another reason:
--
--   * Activity: the GM hovers over a window or token, a window opens, chat
--     arrives, dice land, the combat tracker changes.
--   * The tick: when FGU players are connected and have TableLink loaded, the
--     host and one of them bounce a tiny OOB message back and forth. Each
--     answer wakes the host, which sends the next ping straight away (the
--     approach of MrDDT's Combat Timer extension). It runs only while the
--     companion is running; a player who stops answering is skipped after a
--     couple of seconds.
--
-- At a table where nobody joins through FGU there is no tick; activity still
-- helps.
--

OOB_PING = "tablelink_ping";
OOB_PONG = "tablelink_pong";
local PING_TIMEOUT_SECONDS = 2;

local _bStarted = false;
local _nLastCheck = nil;       -- os.time() of the last inbox check from here
local _sWaitingFor = nil;      -- the player a ping is out to
local _nPingAt = 0;
local _tAnswered = {};         -- players whose TableLink answered
local _nNext = 0;
local _nTicks = 0;
local _nChecks = 0;
local _tWalked = {};            -- windows and controls already hooked (FGU has no setmetatable)

function onInit()
	-- Host and clients: clients answer pings, the host hears the answers.
	if OOBManager and OOBManager.registerOOBMsgHandler then
		OOBManager.registerOOBMsgHandler(OOB_PING, TableLinkWake.onPing);
		OOBManager.registerOOBMsgHandler(OOB_PONG, TableLinkWake.onPong);
	end
end

local function now()
	local bOK, n = pcall(os.time);
	if bOK and type(n) == "number" then
		return n;
	end
	return nil;
end

-- Host only, once the tabletop is up (TableLink.onTabletopInit).
function start()
	_bStarted = true;
	local function try(fn)
		pcall(fn);
	end
	try(function() ChatManager.registerReceiveMessageCallback(TableLinkWake.onActivity); end);
	if ChatManager.registerDiceLandedCallback then
		try(function() ChatManager.registerDiceLandedCallback(TableLinkWake.onActivity); end);
	end
	if Token and Token.addEventHandler then
		try(function() Token.addEventHandler("onHover", TableLinkWake.onActivity); end);
	end
	try(function() DB.addHandler("combattracker.list.*", "onChildUpdate", TableLinkWake.onActivity); end);
	try(function() DB.addHandler("combattracker.combatantgroups.*.combatants.*", "onChildUpdate", TableLinkWake.onActivity); end);
	try(function() DB.addHandler("combattracker.round", "onUpdate", TableLinkWake.onActivity); end);
	if Interface.addKeyedEventHandler then
		try(function() Interface.addKeyedEventHandler("onWindowOpened", "", TableLinkWake.onWindowOpened); end);
	end
	if Interface.getWindows then
		try(function()
			for _, w in ipairs(Interface.getWindows() or {}) do
				TableLinkWake.trackWindow(w);
			end
		end);
	end
end

-- Something made FGU's Lua run: check the inbox (once a second at most) and
-- keep the tick going.
function onActivity()
	if not _bStarted then
		return;
	end
	local nNow = now();
	if nNow and nNow ~= _nLastCheck then
		_nLastCheck = nNow;
		_nChecks = _nChecks + 1;
		TableLink.onFallbackWake();
	end
	TableLinkWake.keepTicking(nNow);
end

-------------------------------------------------------------------------------
-- The tick
-------------------------------------------------------------------------------

function getPlayers()
	local tOut = {};
	local bOK, tUsers = pcall(function() return User.getActiveUsers(); end);
	if not bOK or type(tUsers) ~= "table" then
		return tOut;
	end
	local sHost = (Session and Session.UserName) or "";
	for _, s in ipairs(tUsers) do
		if type(s) == "string" and s ~= "" and s ~= sHost then
			table.insert(tOut, s);
		end
	end
	return tOut;
end

function keepTicking(nNow)
	if not _bStarted or not TableLink.isCompanionUp() then
		return;
	end
	if _sWaitingFor then
		if not nNow or (nNow - _nPingAt) < PING_TIMEOUT_SECONDS then
			return;
		end
		_tAnswered[_sWaitingFor] = nil;   -- no TableLink there (or it left): try another player
		_sWaitingFor = nil;
	end
	local tPlayers = TableLinkWake.getPlayers();
	if #tPlayers == 0 then
		return;
	end
	-- Players whose TableLink answered before; otherwise everyone gets a try in turn.
	local tPick = {};
	for _, s in ipairs(tPlayers) do
		if _tAnswered[s] then
			table.insert(tPick, s);
		end
	end
	if #tPick == 0 then
		tPick = tPlayers;
	end
	_nNext = (_nNext % #tPick) + 1;
	local sUser = tPick[_nNext];
	_sWaitingFor = sUser;
	_nPingAt = nNow or 0;
	local bOK = pcall(Comm.deliverOOBMessage, { type = OOB_PING }, sUser);
	if not bOK then
		_sWaitingFor = nil;
	end
end

-- On a player's FGU: answer the host straight away.
function onPing()
	if Session and Session.IsHost then
		return;
	end
	pcall(Comm.deliverOOBMessage, { type = OOB_PONG }, "");
end

-- On the host: that answer is the tick.
function onPong(msgOOB)
	if not (Session and Session.IsHost) then
		return;
	end
	local sUser = (type(msgOOB) == "table" and msgOOB.user) or _sWaitingFor;
	if sUser then
		_tAnswered[sUser] = true;
	end
	_sWaitingFor = nil;
	_nTicks = _nTicks + 1;
	TableLinkWake.onActivity();
end

-- The Shift nudge woke us: restart the tick if it had stopped.
function kick()
	TableLinkWake.keepTicking(now());
end

function describe()
	local tNames = {};
	for s in pairs(_tAnswered) do
		table.insert(tNames, s);
	end
	table.sort(tNames);
	local sTick = (#tNames > 0) and ("tick with " .. table.concat(tNames, ", ")) or "no tick (no FGU player with TableLink)";
	return string.format("Fallback checks: %d, %s, ticks: %d", _nChecks, sTick, _nTicks);
end

-------------------------------------------------------------------------------
-- Hover on windows and their controls
-------------------------------------------------------------------------------

function onWindowOpened(w)
	TableLinkWake.trackWindow(w);
	TableLinkWake.onActivity();
end

-- Chain onHover/onHoverUpdate so the GM moving the mouse over FGU wakes us.
-- The original handlers still run, unchanged.
function wrapHover(o)
	pcall(function()
		local fHover, fUpdate = o.onHover, o.onHoverUpdate;
		o.onHover = function(...)
			TableLinkWake.onActivity();
			if fHover then
				return fHover(...);
			end
		end
		o.onHoverUpdate = function(...)
			TableLinkWake.onActivity();
			if fUpdate then
				return fUpdate(...);
			end
		end
	end);
end

function trackWindow(w)
	if not w or _tWalked[w] then
		return;
	end
	_tWalked[w] = true;
	TableLinkWake.wrapHover(w);
	local bOK, tControls = pcall(function() return w.getControls(); end);
	if not bOK or type(tControls) ~= "table" then
		return;
	end
	for _, c in pairs(tControls) do
		if not _tWalked[c] then
			_tWalked[c] = true;
			TableLinkWake.wrapHover(c);
			local bSub, wSub = pcall(function() return c.subwindow; end);
			if bSub and wSub then
				TableLinkWake.trackWindow(wSub);
			end
			local bList, tWindows = pcall(function() return c.getWindows and c.getWindows(); end);
			if bList and type(tWindows) == "table" then
				for _, wChild in ipairs(tWindows) do
					TableLinkWake.trackWindow(wChild);
				end
			end
		end
	end
end
