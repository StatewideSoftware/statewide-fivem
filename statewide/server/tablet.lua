local lastOpen, opening, pending, approved, cancelAt, resent, kept, seenAt, session = {}, {}, {}, {}, {}, {}, {}, {}, {}
local generation = {}

local function bump(account)
  local item = Pure.playerItem(account)
  if item then generation[item] = (generation[item] or 0) + 1 end
end

local function withRetry(send, max, current)
  for attempt = 1, max + 1 do
    local res = send()
    local wait = Pure.reportRetry(res, attempt, max)
    if not wait then return res end
    Wait(math.floor(wait * 1000))
    if current and not current() then return res end
  end
end

local function cancelRequest(entry)
  return withRetry(function()
    return api('POST', '/tablet/approval/cancel', 'tablet', { body = { requestToken = entry.token }, retry = false })
  end, Pure.CANCEL_RETRIES)
end

local function reportEnded(account)
  local item = Pure.playerItem(account)
  local stamp = item and generation[item]
  return withRetry(function()
    return api('POST', '/tablet/ended', 'tablet', { body = Pure.withPlayer(account), as = account, retry = false })
  end, Pure.REPORT_RETRIES, function()
    return item == nil or generation[item] == stamp
  end)
end

local function finish(src, entry, payload)
  if pending[src] ~= entry then return false end
  pending[src] = nil
  if payload.url then
    approved[src] = { account = entry.account }
    bump(entry.account)
  end
  if Pure.keepable(payload) then
    kept[src] = { session = entry.session, payload = payload, linkUntil = GetGameTimer() + Pure.APPROVAL_LINK_S * 1000 }
  end
  TriggerClientEvent('statewide:client:tablet', src, payload)
  return true
end

local function poll(src, entry)
  local failures, wait = 0, Pure.APPROVAL_POLL_S
  while pending[src] == entry do
    Wait(math.floor(wait * 1000))
    if pending[src] ~= entry then return end
    if GetGameTimer() >= entry.stopAt then
      if finish(src, entry, { error = 'expired' }) then cancelRequest(entry) end
      return
    end
    local res = api('POST', '/tablet/approval', 'tablet', { body = { requestToken = entry.token }, retry = false })
    local step = Pure.approvalAnswer(res, failures)
    if step.payload then return finish(src, entry, step.payload) end
    if step.error then
      if finish(src, entry, { error = step.error }) and step.cancel then cancelRequest(entry) end
      return
    end
    failures, wait = step.failures, step.wait
  end
end

local function startApproval(src, account, approval, owner)
  local now = GetGameTimer()
  local entry = {
    session = owner,
    account = account,
    token = approval.token,
    code = approval.code,
    endsAt = now + approval.seconds * 1000,
    stopAt = now + (approval.seconds + Pure.APPROVAL_GRACE_S) * 1000,
  }
  pending[src] = entry
  TriggerClientEvent('statewide:client:tablet', src, Pure.approvalWaiting(entry, now))
  poll(src, entry)
end

RegisterNetEvent('statewide:tablet', function()
  local src = tonumber(source)
  if not src or src <= 0 or not Config.tablet.enabled then return end
  if Registration.refuse(src, 'tablet') then return end
  local now = GetGameTimer() / 1000
  local waiting = pending[src]
  if waiting then
    if Pure.cooldown(resent[src], now, 1) then
      resent[src] = now
      TriggerClientEvent('statewide:client:tablet', src, Pure.approvalWaiting(waiting, GetGameTimer()))
    end
    return
  end
  if opening[src] then return end
  session[src] = session[src] or {}
  local answer = kept[src]
  kept[src] = nil
  if answer and answer.session == session[src] then
    return TriggerClientEvent('statewide:client:tablet', src, Pure.keptAnswer(answer, GetGameTimer()))
  end
  if not Pure.cooldown(lastOpen[src], now, Config.tablet.cooldown) then
    return TriggerClientEvent('statewide:client:tablet', src, { error = 'cooldown' })
  end
  lastOpen[src] = now
  local account = Identity.getAccount(src)
  if not account then return TriggerClientEvent('statewide:client:tablet', src, { error = 'no_discord' }) end
  bump(account)
  local ticket = {}
  local owner = session[src]
  opening[src] = ticket
  CreateThread(function()
    local ok, res = pcall(function()
      return api('POST', '/tablet/code', 'tablet', { body = Pure.tabletCodeBody(account, Config.tablet, GetPlayerName(src)), as = account, retry = false })
    end)
    if not ok or type(res) ~= 'table' then res = { status = 0 } end
    local approval = res.status == 201 and Pure.tabletApproval(res.data) or nil
    if opening[src] ~= ticket then
      if approval then cancelRequest(approval) end
      return
    end
    opening[src] = nil
    if approval then return startApproval(src, account, approval, owner) end
    local payload = res.status == 201 and Pure.tabletPayload(res.data) or nil
    if payload then
      TriggerClientEvent('statewide:client:tablet', src, payload)
    else
      TriggerClientEvent('statewide:client:tablet', src, { error = Pure.tabletError(res) })
    end
  end)
end)

RegisterNetEvent('statewide:tablet:cancel', function()
  local src = tonumber(source)
  if not src or src <= 0 then return end
  local entry = pending[src]
  if not entry then return end
  local now = GetGameTimer() / 1000
  if not Pure.cooldown(cancelAt[src], now, 1) then return end
  cancelAt[src] = now
  pending[src] = nil
  CreateThread(function() cancelRequest(entry) end)
end)

RegisterNetEvent('statewide:tablet:seen', function()
  local src = tonumber(source)
  if not src or src <= 0 or not kept[src] then return end
  local now = GetGameTimer() / 1000
  if not Pure.cooldown(seenAt[src], now, 1) then return end
  seenAt[src] = now
  kept[src] = nil
end)

AddEventHandler('playerDropped', function()
  local src = tonumber(source)
  if not src then return end
  lastOpen[src], opening[src], cancelAt[src], resent[src] = nil, nil, nil, nil
  kept[src], seenAt[src], session[src] = nil, nil, nil
  local entry, held = pending[src], approved[src]
  pending[src], approved[src] = nil, nil
  if entry then CreateThread(function() cancelRequest(entry) end) end
  if held then CreateThread(function() reportEnded(held.account) end) end
end)

AddEventHandler('onResourceStop', function(name)
  local from = tonumber(source)
  if (from and from > 0) or name ~= GetCurrentResourceName() then return end
  for src in pairs(kept) do kept[src] = nil end
  for src, entry in pairs(pending) do
    pending[src] = nil
    pcall(function() api('POST', '/tablet/approval/cancel', 'tablet', { body = { requestToken = entry.token }, fire = true }) end)
  end
  for src, held in pairs(approved) do
    approved[src] = nil
    pcall(function() api('POST', '/tablet/ended', 'tablet', { body = Pure.withPlayer(held.account), as = held.account, fire = true }) end)
  end
end)
