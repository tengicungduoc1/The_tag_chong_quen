"""Prevent packaged ESP-IDF and its bootloader from resolving an unrelated parent .git."""
import os
import json
import re
from pathlib import Path

Import('env')  # supplied by PlatformIO/SCons
sdk = Path(env.PioPlatform().get_package_dir('framework-espidf')).resolve()
ceiling = os.pathsep.join(filter(None, (str(sdk.parent), os.environ.get('GIT_CEILING_DIRECTORIES'))))
os.environ['GIT_CEILING_DIRECTORIES'] = ceiling
env['ENV']['GIT_CEILING_DIRECTORIES'] = ceiling

# IDF discovers component dependencies in a separate CMake script. Cache
# variables from the project configure are not visible there.
special_wifi = env.subst('$PIOENV') == 'special-c3-wifi'
os.environ['CQV_WIFI_BUILD'] = env['ENV']['CQV_WIFI_BUILD'] = '1' if special_wifi else '0'
if special_wifi:
    path = Path(os.environ.get('LOCALAPPDATA', str(Path.home()))) / 'ChongQuen/cq-build.json'
    origin = os.environ.get('CQV_SUPABASE_URL')
    if origin is None and path.is_file():
        origin = json.loads(path.read_text(encoding='utf-8-sig')).get('SUPABASE_URL')
    if origin:
        if not isinstance(origin, str) or not re.fullmatch(r'https://[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?\.[a-z]{2,}/?', origin) or len(origin)>150:
            raise ValueError('Invalid public CQV_SUPABASE_URL/SUPABASE_URL')
        url = origin.rstrip('/') + '/functions/v1/cq-vehicle'
        env.Append(CPPDEFINES=[('CQV_BUILD_URL', env.StringifyMacro(url))])
