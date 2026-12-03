local cfg = Config.qb or {}
local loaded = {}
local generation = {}
local licenseSent = {}
local vehicleSent = {}
local warned = {}
local unmappedSeen = {}
local looping, picking = false, false

local function warnOnce(key, line)
  if warned[key] then return end
  warned[key] = true
  print(('^3[statewide] %s^7'):format(line))
end

local function kindActive()
  if Modules.active.qbox then return 'qbox' end
  if Modules.active.qbcore then return 'qbcore' end
  return nil
end

local function decode(text)
  return json.decode(text)
end

local function syncOpts()
  local s = Config.sync or {}
  return { dateOrder = cfg.dateOrder or s.dateOrder, genders = s.genders, decode = decode }
end

local function sessionOptions()
  return { label = QbPure.SOURCE, map = {}, autoDuty = false }
end

local function query(sql, params)
  if GetResourceState('oxmysql') ~= 'started' then return nil, 'oxmysql is not started' end
  local p, settled = promise.new(), false
  local function settle(rows)
    if settled then return end
    settled = true
    p:resolve(rows)
  end
  local ok, err = pcall(function()
    exports.oxmysql:query(sql, params, settle)
  end)
  if not ok then return nil, err end
  SetTimeout(15000, function() settle(false) end)
  local rows = Citizen.Await(p)
  if type(rows) ~= 'table' then return nil, 'query failed' end
  return rows
end

local function syncing()
  local name = Sync.activeName()
  return name == 'qbox' or name == 'qbcore'
end

local function sessionOn()
  if cfg.activeCharacter == false then return false end
  if Modules.active.nat or Modules.active.c7fw then
    warnOnce('session', 'qb module: the active character is left to the nat or c7fw module while it runs.')
    return false
  end
  return true
end

local function noteUnmapped(codes)
  for i = 1, #codes do
    local code = codes[i]
    if not unmappedSeen[code] then
      unmappedSeen[code] = true
      print(('^3[statewide] qb module: license %s is not in Config.qb.licenses; it is not synced.^7'):format(code))
    end
  end
end

local function pushLicenses(src, citizenid, metadata)
  local items, unmapped = QbPure.licenses(citizenid, cfg.licenses, QbPure.held(QbPure.licensesOf(metadata, decode)))
  noteUnmapped(unmapped)
  local sent = licenseSent[src] or {}
  licenseSent[src] = sent
  for i = 1, #items do
    local id = items[i].externalId
    if not sent[id] then
      sent[id] = true
      Sync.push('licenses', items[i])
    end
  end
end

local function vehicleRows(citizenids)
  local rows = {}
  for _, batch in ipairs(Pure.chunk(citizenids, QbPure.IN_MAX)) do
    local got, err = query(QbPure.vehicleSelect(#batch), batch)
    if not got then
      warnOnce('vehicles', ('qb module could not read player_vehicles: %s'):format(tostring(err)))
      return nil
    end
    for i = 1, #got do rows[#rows + 1] = got[i] end
  end
  return rows
end

local function pushVehicles(rows, changedOnly)
  for i = 1, #rows do
    local item = QbPure.vehicle(rows[i])
    if item then
      local key = QbPure.vehicleKey(item)
      local sent = vehicleSent[item.ownerExternalId] or {}
      vehicleSent[item.ownerExternalId] = sent
      if not changedOnly or sent[item.externalId] ~= key then
        sent[item.externalId] = key
        Sync.push('vehicles', rows[i])
      end
    end
  end
end

local function forget(src)
  local citizenid = loaded[src]
  loaded[src] = nil
  licenseSent[src] = nil
  if not citizenid then return end
  for _, other in pairs(loaded) do
    if other == citizenid then return end
  end
  vehicleSent[citizenid] = nil
end

function Qb.loadCharacter(src, kind)
  src = tonumber(src)
  if not src or src <= 0 or kindActive() ~= kind then return end
  local gen = (generation[src] or 0) + 1
  generation[src] = gen
  forget(src)
  local data = Qb.player(src, kind)
  if not data then return end
  if not QbPure.owns(data.license, GetPlayerIdentifiers(src)) then return Framework.refused(QbPure.SOURCE, src, 'not_owner') end
  local account = Identity.getAccount(src)
  if not account then return Notify.player(src, L('no_discord'), 'error') end
  local row = QbPure.fromPlayer(data, account)
  local item = QbPure.character(row, syncOpts())
  if not item then return Framework.refused(QbPure.SOURCE, src, 'validation') end
  loaded[src] = item.externalId
  if syncing() then
    Sync.push('characters', row)
    local rows = vehicleRows({ item.externalId })
    if generation[src] ~= gen then return end
    if rows then pushVehicles(rows, false) end
    pushLicenses(src, item.externalId, data.metadata)
  end
  if sessionOn() then Framework.apply(src, QbPure.active(item), sessionOptions()) end
end

function Qb.unloadCharacter(src)
  src = tonumber(src)
  if not src or src <= 0 then return end
  generation[src] = (generation[src] or 0) + 1
  local had = loaded[src] ~= nil
  forget(src)
  if had and sessionOn() then Framework.apply(src, nil, sessionOptions()) end
end

function Qb.licensesChanged(src, kind)
  src = tonumber(src)
  if not src or not loaded[src] or not syncing() then return end
  local data = Qb.player(src, kind)
  if not data or data.citizenid ~= loaded[src] then return end
  pushLicenses(src, loaded[src], data.metadata)
end

function Qb.rescan()
  local kind = kindActive()
  if not kind or not syncing() then return end
  local citizenids, seen = {}, {}
  for src, citizenid in pairs(loaded) do
    if not seen[citizenid] then
      seen[citizenid] = true
      citizenids[#citizenids + 1] = citizenid
    end
    local data = Qb.player(src, kind)
    if data and data.citizenid == citizenid then pushLicenses(src, citizenid, data.metadata) end
  end
  if #citizenids == 0 then return end
  table.sort(citizenids)
  local rows = vehicleRows(citizenids)
  if rows then pushVehicles(rows, true) end
end

local function rescanTick()
  local ok, err = pcall(Qb.rescan)
  if not ok then print(('^1[statewide] qb module: %s^7'):format(tostring(err))) end
  SetTimeout(math.max(60, tonumber(cfg.rescanSeconds) or 300) * 1000, rescanTick)
end

local function pickUp()
  if picking then return end
  picking = true
  CreateThread(function()
    picking = false
    local kind = kindActive()
    if not kind then return end
    local players = GetPlayers()
    for i = 1, #players do
      local ok, err = pcall(Qb.loadCharacter, tonumber(players[i]), kind)
      if not ok then print(('^1[statewide] qb module: %s^7'):format(tostring(err))) end
    end
  end)
end

function Qb.start()
  if not looping then
    looping = true
    SetTimeout(math.max(60, tonumber(cfg.rescanSeconds) or 300) * 1000, rescanTick)
  end
  pickUp()
end

local function adapter(kind)
  return {
    source = QbPure.SOURCE,
    normalize = function(entity, row)
      if entity == 'characters' then return QbPure.character(row, syncOpts()) end
      if entity == 'vehicles' then return QbPure.vehicle(row) end
      if entity == 'licenses' then return QbPure.license(row) end
      return nil, 'unknown entity'
    end,
    page = function(entity, offset, limit)
      if entity == 'characters' then return query(QbPure.SELECT_CHARACTERS[kind], { limit, offset }) end
      if entity == 'vehicles' then return query(QbPure.SELECT_VEHICLES, { limit, offset }) end
      local rows, err = query(QbPure.SELECT_LICENSES, { limit, offset })
      if not rows then return nil, err end
      local items = {}
      for i = 1, #rows do
        local list, unmapped = QbPure.licenses(rows[i].citizenid, cfg.licenses, QbPure.held(QbPure.licensesOf(rows[i].metadata, decode)))
        noteUnmapped(unmapped)
        for j = 1, #list do items[#items + 1] = list[j] end
      end
      return items, nil, #rows
    end,
  }
end

Sync.register('qbox', adapter('qbox'))
Sync.register('qbcore', adapter('qbcore'))
Sync.auto = function() return QbPure.adapterOf('auto', Modules.active) end

local function trigger(fn, wanted)
  return function(...)
    local kind = kindActive()
    if not kind or not QbPure.trusted(source, GetInvokingResource(), Qb.names()[kind]) then return end
    if wanted and not wanted(...) then return end
    local args = table.pack(...)
    CreateThread(function()
      local ok, err = pcall(fn, kind, table.unpack(args, 1, args.n))
      if not ok then print(('^1[statewide] qb module: %s^7'):format(tostring(err))) end
    end)
  end
end

AddEventHandler('QBCore:Server:PlayerLoaded', trigger(function(kind, player)
  local data = type(player) == 'table' and player.PlayerData
  Qb.loadCharacter(type(data) == 'table' and data.source, kind)
end))

AddEventHandler('QBCore:Server:OnPlayerUnload', trigger(function(_, src) Qb.unloadCharacter(src) end))
AddEventHandler('qbx_core:server:playerLoggedOut', trigger(function(_, src) Qb.unloadCharacter(src) end))

AddEventHandler('qbx_core:server:onSetMetaData', trigger(function(kind, _, _, _, src)
  Qb.licensesChanged(src, kind)
end, QbPure.metaKeyWanted))

AddEventHandler('QBCore:Server:OnPlayerUpdated', trigger(function(kind, src)
  Qb.licensesChanged(src, kind)
end, function(_, key) return QbPure.updateKeyWanted(key) end))

AddEventHandler('playerDropped', function()
  local src = tonumber(source)
  if not src then return end
  generation[src] = (generation[src] or 0) + 1
  forget(src)
end)

local function idleQbcore()
  if not (Modules.active.qbox and Modules.active.qbcore) then return end
  Modules.active.qbcore = nil
  print('[statewide] qbcore module idle: qbox is active')
end

local function reset()
  loaded, licenseSent, vehicleSent = {}, {}, {}
end

local names = Qb.names()
Modules.resolve('qbox', Qb.start, false)
Modules.resolve('qbcore', Qb.start, false)
idleQbcore()

AddEventHandler('onResourceStart', function(started)
  if started == names.qbox or started == names.qbcore then idleQbcore() end
end)

AddEventHandler('onResourceStop', function(stopped)
  if stopped ~= names.qbox and stopped ~= names.qbcore then return end
  reset()
  if stopped ~= names.qbox or Modules.active.qbcore then return end
  if ErsMap.mode((Config.modules or {}).qbcore, GetResourceState(names.qbcore)) ~= 'on' then return end
  Modules.active.qbcore = true
  print(('[statewide] qbcore module on: %s stopped'):format(names.qbox))
  CreateThread(Modules.heartbeat)
  Qb.start()
end)

local modes = Config.modules or {}
if not kindActive() and (ErsMap.mode(modes.qbox, nil) ~= 'off' or ErsMap.mode(modes.qbcore, nil) ~= 'off') then
  print(('[statewide] qb module: not detected (%s and %s are not started)'):format(names.qbox, names.qbcore))
end
