QbPure = {}

QbPure.SOURCE = 'qbcore'
QbPure.NO_DOB = '00-00-0000'
QbPure.IN_MAX = 100

QbPure.SELECT_CHARACTERS = {
  qbcore = 'SELECT `citizenid`, `license`, `charinfo` FROM `players` ORDER BY `citizenid` LIMIT ? OFFSET ?',
  qbox = 'SELECT p.`citizenid`, p.`license`, p.`charinfo`, p.`phone_number`, u.`license` AS `user_license`, u.`discord` AS `user_discord` FROM `players` p LEFT JOIN `users` u ON u.`userId` = p.`userId` ORDER BY p.`citizenid` LIMIT ? OFFSET ?',
}
QbPure.SELECT_LICENSES = 'SELECT `citizenid`, `metadata` FROM `players` ORDER BY `citizenid` LIMIT ? OFFSET ?'
QbPure.SELECT_VEHICLES = 'SELECT `id`, `citizenid`, `plate`, `vehicle` FROM `player_vehicles` ORDER BY `id` LIMIT ? OFFSET ?'
QbPure.SELECT_VEHICLES_OF = 'SELECT `id`, `citizenid`, `plate`, `vehicle` FROM `player_vehicles` WHERE `citizenid` = ?'
QbPure.SELECT_VEHICLES_IN = 'SELECT `id`, `citizenid`, `plate`, `vehicle` FROM `player_vehicles` WHERE `citizenid` IN (%s)'

function QbPure.vehicleSelect(n)
  if n == 1 then return QbPure.SELECT_VEHICLES_OF end
  return QbPure.selectVehiclesIn(n)
end

function QbPure.selectVehiclesIn(n)
  n = type(n) == 'number' and math.tointeger(n) or nil
  if not n or n < 1 or n > QbPure.IN_MAX then return nil end
  return QbPure.SELECT_VEHICLES_IN:format(('?, '):rep(n - 1) .. '?')
end

local function text(value, max)
  if type(value) == 'number' then value = tostring(value) end
  if type(value) ~= 'string' then return nil end
  value = value:match('^%s*(.-)%s*$')
  if value == '' or #value > max or value:find('[%c<>]') then return nil end
  return value
end

function QbPure.citizenid(value)
  if type(value) ~= 'string' or #value < 1 or #value > 50 or not value:match('^[%w_%-]+$') then return nil end
  return value
end

function QbPure.decode(value, decoder)
  if type(value) == 'table' then return value end
  if type(value) ~= 'string' or type(decoder) ~= 'function' or #value > 65536 then return nil end
  local ok, out = pcall(decoder, value)
  if ok and type(out) == 'table' then return out end
  return nil
end

local function licenseOf(value)
  if type(value) ~= 'string' then return nil end
  local hex = value:match('^license:(%x+)$')
  if hex and #hex == 40 then return 'license:' .. hex:lower() end
  return nil
end

function QbPure.owner(row)
  if type(row) ~= 'table' then return nil end
  local license = licenseOf(row.license) or licenseOf(row.user_license)
  local discord = Pure.frameworkDiscord(row.user_discord)
  if not license and not discord then return nil end
  return { discordId = discord, license = license }
end

function QbPure.owns(dataLicense, identifiers)
  if type(dataLicense) ~= 'string' or dataLicense == '' or type(identifiers) ~= 'table' then return false end
  for i = 1, #identifiers do
    local id = identifiers[i]
    if type(id) == 'string' and (id:sub(1, 8) == 'license:' or id:sub(1, 9) == 'license2:') and id == dataLicense then return true end
  end
  return false
end

function QbPure.dob(value, order)
  if type(value) ~= 'string' or value:match('^%s*(.-)%s*$') == QbPure.NO_DOB then return nil end
  return Pure.parseDob(value, order, os.date('!%Y-%m-%d'))
end

function QbPure.character(row, opts)
  if type(row) ~= 'table' then return nil, 'invalid' end
  opts = opts or {}
  local id = QbPure.citizenid(row.citizenid)
  if not id then return nil, 'no id' end
  local owner = QbPure.owner(row)
  if not owner then return nil, 'no owner identifier' end
  local info = QbPure.decode(row.charinfo, opts.decode)
  if not info then return nil, 'no charinfo' end
  local item = {
    externalId = id,
    discordId = owner.discordId,
    license = owner.license,
    firstName = text(info.firstname, 40),
    lastName = text(info.lastname, 40),
    dob = QbPure.dob(info.birthdate, opts.dateOrder),
    gender = Pure.syncGender(info.gender, opts.genders),
    phone = text(row.phone_number, 20) or text(info.phone, 20),
  }
  if item.gender and #item.gender > 40 then item.gender = nil end
  if not item.firstName or not item.lastName then return nil, 'missing name' end
  if not item.dob then return nil, 'missing date of birth' end
  return item
end

function QbPure.fromPlayer(data, account)
  if type(data) ~= 'table' or type(account) ~= 'table' then return nil end
  return {
    citizenid = data.citizenid,
    charinfo = data.charinfo,
    phone_number = data.phone_number,
    license = not account.discordId and account.license or nil,
    user_discord = account.discordId,
  }
end

function QbPure.metaKeyWanted(key)
  return key == 'licences'
end

function QbPure.updateKeyWanted(key)
  return key == 'metadata' or key == 'all'
end

function QbPure.active(item)
  if type(item) ~= 'table' then return nil end
  return { externalSource = QbPure.SOURCE, externalId = item.externalId, firstName = item.firstName, lastName = item.lastName, dob = item.dob, gender = item.gender }
end

function QbPure.licensesOf(metadata, decoder)
  local meta = QbPure.decode(metadata, decoder)
  local map = meta and meta.licences
  if type(map) ~= 'table' then return {} end
  return map
end

function QbPure.held(map)
  local out = {}
  if type(map) ~= 'table' then return out end
  for code, value in pairs(map) do
    if type(code) == 'string' and code:match('^[%w_%-]+$') and #code <= 40 and (value == true or value == 1) then out[#out + 1] = code end
  end
  table.sort(out)
  return out
end

function QbPure.licenses(citizenid, map, held)
  local id = QbPure.citizenid(citizenid)
  local items, unmapped = {}, {}
  if not id then return items, unmapped end
  for i = 1, #(held or {}) do
    local code = held[i]
    local kind = type(map) == 'table' and text(map[code], 60) or nil
    if kind then
      items[#items + 1] = { externalId = id .. ':' .. code, ownerExternalId = id, type = kind }
    else
      unmapped[#unmapped + 1] = code
    end
  end
  return items, unmapped
end

function QbPure.license(item)
  if type(item) ~= 'table' then return nil, 'invalid' end
  local owner = QbPure.citizenid(item.ownerExternalId)
  local kind = text(item.type, 60)
  if not owner or not kind or type(item.externalId) ~= 'string' or item.externalId:sub(1, #owner + 1) ~= owner .. ':' then return nil, 'invalid' end
  return { externalId = item.externalId, ownerExternalId = owner, type = kind }
end

function QbPure.vehicle(row)
  if type(row) ~= 'table' then return nil, 'invalid' end
  local id = math.tointeger(tonumber(row.id))
  if not id or id < 0 then return nil, 'no id' end
  local owner = QbPure.citizenid(row.citizenid)
  if not owner then return nil, 'no owner' end
  local plate = type(row.plate) == 'string' and row.plate:upper():gsub('%s+', '') or nil
  local model = text(row.vehicle, 40)
  if not plate or plate == '' or #plate > 20 or not model then return nil, 'missing plate or model' end
  return { externalId = tostring(id), ownerExternalId = owner, plate = plate, model = model }
end

function QbPure.vehicleKey(item)
  return ('%s|%s|%s|%s'):format(item.externalId, item.ownerExternalId, item.plate, item.model)
end

function QbPure.trusted(src, invoker, expected)
  return Pure.isServerSource(src) and type(expected) == 'string' and invoker == expected
end

function QbPure.adapterOf(framework, active)
  if framework ~= 'auto' then return framework or 'standalone' end
  if active.qbox then return 'qbox' end
  if active.qbcore then return 'qbcore' end
  return 'standalone'
end

return QbPure
