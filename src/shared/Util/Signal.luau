--!strict
-- Small typed signal. Pure: no Roblox globals. Handlers run synchronously, in
-- connection order. Disconnecting (or connecting) during a fire is safe: a
-- handler disconnected mid-fire is not called afterwards, and handlers added
-- mid-fire first run on the next fire. Handlers are isolated: an error in one
-- does not skip the others; errors are reported after all handlers ran.

export type Connection = {
	connected: boolean,
	disconnect: (self: Connection) -> (),
}

type Entry = { fn: (...any) -> (), connection: Connection }

export type Signal<T...> = {
	connect: (self: Signal<T...>, fn: (T...) -> ()) -> Connection,
	once: (self: Signal<T...>, fn: (T...) -> ()) -> Connection,
	fire: (self: Signal<T...>, T...) -> (),
	destroy: (self: Signal<T...>) -> (),
}

type Impl = {
	_entries: { Entry },
	_destroyed: boolean,
}

local Signal = {}
Signal.__index = Signal

-- Receives each handler error (message + traceback) after a fire completes.
-- nil = print it. Module-level so pure code needs no Roblox globals; a
-- Roblox-side bootstrap may set it to `warn`.
Signal.onError = nil :: ((err: string) -> ())?

local DEAD_CONNECTION: Connection = {
	connected = false,
	disconnect = function() end,
}

function Signal.new<T...>(): Signal<T...>
	local self: Impl = { _entries = {}, _destroyed = false }
	return (setmetatable(self, Signal) :: any) :: Signal<T...>
end

local function connectImpl(self: Impl, fn: (...any) -> ()): Connection
	if self._destroyed then
		return DEAD_CONNECTION
	end
	local entry: Entry
	local connection: Connection
	connection = {
		connected = true,
		disconnect = function(c: Connection)
			if not c.connected then
				return
			end
			c.connected = false
			local entries = self._entries
			local i = table.find(entries, entry)
			if i then
				-- Copy-on-write so an in-flight fire keeps iterating its snapshot.
				local copy = table.clone(entries)
				table.remove(copy, i)
				self._entries = copy
			end
		end,
	}
	entry = { fn = fn, connection = connection }
	local copy = table.clone(self._entries)
	table.insert(copy, entry)
	self._entries = copy
	return connection
end

function Signal.connect(self: Impl, fn: (...any) -> ()): Connection
	return connectImpl(self, fn)
end

function Signal.once(self: Impl, fn: (...any) -> ()): Connection
	local connection: Connection
	connection = connectImpl(self, function(...)
		connection:disconnect()
		fn(...)
	end)
	return connection
end

local function report(err: string)
	local hook = Signal.onError
	if hook then
		-- A failing hook must not break the caller of fire either.
		local ok, hookErr = pcall(hook, err)
		if ok then
			return
		end
		print(`[Signal] onError hook failed: {tostring(hookErr)}`)
	end
	print(`[Signal] handler error: {err}`)
end

function Signal.fire(self: Impl, ...: any)
	local snapshot = self._entries
	local errors: { string }? = nil
	for _, entry in snapshot do
		if entry.connection.connected then
			local ok, err = xpcall(entry.fn, debug.traceback, ...)
			if not ok then
				errors = errors or {}
				table.insert(errors :: { string }, tostring(err))
			end
		end
	end
	if errors then
		for _, err in errors do
			report(err)
		end
	end
end

function Signal.destroy(self: Impl)
	self._destroyed = true
	for _, entry in self._entries do
		entry.connection.connected = false
	end
	self._entries = {}
end

return Signal
