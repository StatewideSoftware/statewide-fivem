Qb = Qb or {}

Qb.ORDER = { 'qbox', 'qbcore' }

function Qb.names()
  local r = (Config.qb or {}).resources or {}
  return { qbox = r.qbox or 'qbx_core', qbcore = r.qbcore or 'qb-core' }
end

local function viaExport(name, src)
  local ok, player = pcall(function() return exports[name]:GetPlayer(src) end)
  if ok and type(player) == 'table' then return player end
  return nil
end

local function viaCore(name, src)
  local ok, core = pcall(function() return exports[name]:GetCoreObject() end)
  local fns = ok and type(core) == 'table' and type(core.Functions) == 'table' and core.Functions or nil
  if not fns or not Pure.callable(fns.GetPlayer) then return nil end
  local fine, player = pcall(fns.GetPlayer, src)
  if fine and type(player) == 'table' then return player end
  return nil
end

function Qb.player(src, kind)
  src = tonumber(src)
  if not src or src <= 0 then return nil end
  local names = Qb.names()
  for i = 1, #Qb.ORDER do
    local k = Qb.ORDER[i]
    local name = names[k]
    if (kind == nil or kind == k) and GetResourceState(name) == 'started' then
      local player = viaExport(name, src) or viaCore(name, src)
      local data = player and player.PlayerData
      if type(data) == 'table' then return data, k end
    end
  end
  return nil
end
