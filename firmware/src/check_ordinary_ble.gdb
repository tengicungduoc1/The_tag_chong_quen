# Offline only: riscv32-esp-elf-gdb -nx -batch firmware.elf -x check_ordinary_ble.gdb
set $svc = &services[1]
set $chrs = $svc->characteristics
if $svc->type != 1 || services[2].type != 0 || $chrs[2].uuid != 0
  echo Unexpected ordinary service or open legacy route\n
  quit 1
end
if primary_adv.uuids128 != (ble_uuid128_t *)$svc->uuid || primary_adv.num_uuids128 != 1 || !primary_adv.uuids128_is_complete || primary_adv.name != 0
  echo Ordinary service missing from unconfigured primary advertisement\n
  quit 1
end
set $i = 0
while $i < 3
  if $i == 0
    set $uuid = (ble_uuid128_t *)$svc->uuid
    set $short = 1
  else
    set $char = &$chrs[$i-1]
    set $uuid = (ble_uuid128_t *)$char->uuid
    set $short = $i + 4
    if $char->flags != 0x120a || $char->min_key_size != 16 || $char->access_cb != access || $char->descriptors != 0
      echo CQ4 requires encrypted read/write with a 16-byte key\n
      quit 1
    end
  end
  if $uuid->u.type != 128 || *(unsigned long long *)&$uuid->value[0] != 0x820c88e8ad193bac || *(unsigned long long *)&$uuid->value[8] != 0x5b1c000014b74215 + ($short * 0x100000000)
    echo Incorrect 128-bit wire UUID\n
    quit 1
  end
  set $i = $i + 1
end
echo CQ4 linked image: ordinary UUID, encrypted claim and ops, no legacy routes\n
