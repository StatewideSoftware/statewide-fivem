Lifecycle = { generation = 0, announced = nil, aop = nil, shutdownSent = false }

function Lifecycle.setAop(v)
  local name = Pure.aopName(v)
  Lifecycle.aop = name
  SetConvar('statewide_aop', name or '')
end

Lifecycle.UPDATE_CHECK_S = 21600

local function fromPlayer()
  local s = tonumber(source)
  return s ~= nil and s > 0
end

function Lifecycle.checkVersion(initial)
  local res = api('GET', '/health', 'any')
  if res.status ~= 200 or not res.data then return end
  Lifecycle.setAop(res.data.aop)
  if initial then
    print(('[statewide] connected to %s (API v%s), resource %s'):format(res.data.community and res.data.community.name or '?', res.data.apiVersion or '?', Http.version))
    if Pure.versionLessThan(Http.version, res.data.minResourceVersion) then
      print(('^3[statewide] this resource (%s) is older than the oldest version the API supports (%s): update it.^7'):format(Http.version, res.data.minResourceVersion))
    end
  end
  local line, latest = Pure.updateNotice(Http.version, res.data, Lifecycle.announced)
  if line then
    print(line)
    Lifecycle.announced = latest
  end
end

function Lifecycle.watchUpdates(generation)
  while generation == Lifecycle.generation do
    Wait(Lifecycle.UPDATE_CHECK_S * 1000)
    if generation ~= Lifecycle.generation then return end
    pcall(Lifecycle.checkVersion, false)
  end
end

function Lifecycle.reconcile()
  if SceneMarkers then SceneMarkers.load() end
  if Wraith then Wraith.load() end
  local connected, everyone = {}, {}
  for _, s in ipairs(GetPlayers()) do
    local src = tonumber(s)
    local account = Identity.getAccount(src)
    if account then
      everyone[#everyone + 1] = src
      if account.discordId then connected[account.discordId] = src end
      if account.license then connected[account.license] = src end
      local p = State.get(src)
      if not Pure.sameAccount(p.account, account) then p.membershipId = nil end
      local membershipId = p.membershipId or State.memberOf(account.license)
      if membershipId then connected[membershipId] = src end
      p.discordId, p.account = account.discordId, account
    end
  end
  local res = api('GET', '/units', 'units')
  if res.status ~= 200 or not res.data then return end
  State.noteUnits(res.data.units)
  for _, gone in ipairs(Pure.staleGameUnits(res.data.units, connected, State.ours())) do
    local who = { discordId = gone.discordId, license = gone.license }
    local opts = { params = { discordId = Pure.playerSlot(who) }, query = { reason = 'game_drop' } }
    if gone.license then opts.as, opts.retry = who, true end
    local off = api('DELETE', '/units/duty/{discordId}', 'units', opts)
    if off.status == 204 or (off.problem and off.problem.code == 'not_found') then State.release(who, gone.membershipId) end
  end
  local ranked = Pure.rankOrder(everyone, function(src)
    local p = State.peek(src)
    return State.joinRank(p and p.account)
  end)
  for _, src in ipairs(ranked) do
    State.refresh(src, 'low')
    Wait(100)
  end
  if CallHud then CallHud.refreshAll() end
end

function Lifecycle.start()
  Lifecycle.generation = Lifecycle.generation + 1
  local generation = Lifecycle.generation
  Commands.register()
  Events.start(generation)
  Locations.start(generation)
  Modules.start(generation)
  if ClockIn then ClockIn.watch(generation) end
  State.revalidate(generation)
  CreateThread(function()
    Lifecycle.checkVersion(true)
    Commands.loadCardTheme()
    Lifecycle.reconcile()
    Lifecycle.watchUpdates(generation)
  end)
end

AddEventHandler('playerJoining', function()
  local src = tonumber(source)
  local token = State.join(src)
  local account = Identity.getAccount(src)
  Http.pace(function()
    if State.token(src) == token then State.refresh(src, 'low') end
  end, function()
    return State.joinRank(account)
  end)
end)

Lifecycle.SIGN_OFF_BATCH = 10
Lifecycle.SIGN_OFF_GAP_MS = 1000

AddEventHandler('txAdmin:events:serverShuttingDown', function()
  if fromPlayer() then return end
  Lifecycle.shutdownSent = true
  local units = {}
  for src, p in pairs(State.all()) do
    local account = Pure.accountOfState(p)
    if p.unit and account then units[#units + 1] = { src = src, account = account } end
  end
  CreateThread(function()
    for i, batch in ipairs(Pure.chunk(units, Lifecycle.SIGN_OFF_BATCH)) do
      if i > 1 then Wait(Lifecycle.SIGN_OFF_GAP_MS) end
      for _, u in ipairs(batch) do
        CreateThread(function() Commands.offDuty(u.src, u.account, 'game_drop') end)
      end
    end
  end)
end)

local stopped = false

AddEventHandler('onResourceStop', function(name)
  if fromPlayer() or name ~= GetCurrentResourceName() then return end
  pcall(State.clearBags)
  if Registration then pcall(Registration.clearBags) end
  if Lifecycle.shutdownSent or stopped then return end
  stopped = true
  for _, p in pairs(State.all()) do
    local account = Pure.accountOfState(p)
    if p.unit and account then
      pcall(function()
        api('POST', '/units/{discordId}/connection', 'units', { params = { discordId = Pure.playerSlot(account) }, body = { connected = false }, as = account, fire = true })
      end)
    end
  end
end)

Lifecycle.start()
