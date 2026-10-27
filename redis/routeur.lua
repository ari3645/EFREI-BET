
local function router_evenement(keys, args)
  local publie, traitement = keys[1], keys[2]

  local brut = redis.call('LMOVE', publie, traitement, 'LEFT', 'RIGHT')
  if not brut then
    return false            -- rien à router
  end

  local evenement = cjson.decode(brut)
  local recepteurs = evenement['recepteur']
  if type(recepteurs) ~= 'table' then
    recepteurs = { recepteurs }
  end

  for _, nom in ipairs(recepteurs) do
    redis.call('RPUSH', 'events:' .. string.lower(nom) .. ':ready', brut)
  end

  redis.call('LREM', traitement, 1, brut)
  return brut
end

redis.register_function{
  function_name = 'router_evenement',
  callback = router_evenement,
  flags = { 'no-cluster' }   -- les clés des récepteurs sont calculées dans le script
}
