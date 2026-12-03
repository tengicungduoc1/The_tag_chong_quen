"""Check scan-response and GATT source seams against the Android contract; no radio."""
from pathlib import Path
import re
from uuid import UUID

root = Path(__file__).resolve().parents[2]
firmware = root / 'firmware'
source = (firmware / 'src/main.c').read_text(encoding='utf-8')
android = next((root / 'client/android/app/src/main/kotlin').rglob('OrdinaryTags.kt')).read_text(encoding='utf-8')
macro = re.search(r'^#define UUID_AT\(n\) BLE_UUID128_INIT\(([^)]*)\)', source, re.M).group(1)
for name, kotlin in [('ordinary_uuid', 'service'), ('claim_uuid', 'claim3'), ('ops_uuid', 'operations')]:
    number = re.search(rf'{name}=UUID_AT\((\d+)\)', source).group(1)
    wire = bytes(int(token, 0) for token in macro.replace('n', number).split(','))
    expected = re.search(rf'val {kotlin}: UUID = UUID.fromString\("([\da-f-]+)"\)', android).group(1)
    assert wire == UUID(expected).bytes[::-1], kotlin
assert re.search(r'uint8_t manufacturer\[11\];\s*cq4_discovery\(manufacturer\);', source)
assert re.search(r'response=\{\.uuids128=&ordinary_uuid,\.num_uuids128=1,\s*\.uuids128_is_complete=1,\.mfg_data=manufacturer,\.mfg_data_len=sizeof manufacturer\};', source)
assert 'ble_gap_adv_rsp_set_fields(&response)' in source
assert 2 + 16 + 2 + 11 == 31
identity = (firmware / 'src/ownership_esp.c').read_text(encoding='utf-8')
assert 'mfg[0]=mfg[1]=0xff;' in identity
assert 'mfg[2]=(CQ_VEHICLE ? 0x42 : 0x40)+(cq4_owned() ? 1 : 0);' in identity
assert 'marker !in 0x40..0x43' in android
assert 'memcpy(mfg+3,id,sizeof id);' in identity and 'bytes?.size != 9' in android
assert 'usb_serial_jtag' not in source + identity and 'nvs_flash_erase' not in source + identity
for name in ('sdkconfig.defaults', *(f'.pio/build/{p}/config/sdkconfig.h' for p in ('ordinary-c3', 'special-c3'))):
    settings = (firmware / name).read_text(encoding='utf-8').splitlines()
    assert any(line in settings for line in ('CONFIG_BT_NIMBLE_SM_SC=y', '#define CONFIG_BT_NIMBLE_SM_SC 1')), name
    assert all(line not in settings for line in ('CONFIG_BT_NIMBLE_SM_LEGACY=y', '#define CONFIG_BT_NIMBLE_SM_LEGACY 1')), name
    assert any(line in settings for line in ('CONFIG_BT_NIMBLE_SM_SC_ONLY=0', '#define CONFIG_BT_NIMBLE_SM_SC_ONLY 0')), name
    assert any(line in settings for line in ('CONFIG_BT_NIMBLE_NVS_PERSIST=y', '#define CONFIG_BT_NIMBLE_NVS_PERSIST 1')), name
print('PASS CQ4 ordinary/vehicle discovery, Android UUIDs, Secure Connections, persistent bonds and closed legacy path')
