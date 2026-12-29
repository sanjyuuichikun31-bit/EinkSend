"""Check Xcode's icon output before each installation."""
import plistlib
import subprocess
import tempfile
from pathlib import Path

def verify_icons(app, plist='Info.plist', universal=False):
    info=plistlib.loads((app/plist).read_bytes())
    catalog=app/'Assets.car'
    if not catalog.is_file() or catalog.stat().st_size < 1024:
        raise ValueError('缺少编译后的图标资源，已停止安装')
    for key in ('CFBundleIcons','CFBundleIcons~ipad'):
        icon=info.get(key,{}).get('CFBundlePrimaryIcon',{})
        if icon.get('CFBundleIconName')!='EinkSend':
            raise ValueError('主图标配置缺失 '+key+'，已停止安装')
    if universal:
        for name in ('EinkSend60x60@2x.png','EinkSend76x76@2x~ipad.png'):
            if not (app/name).is_file() or not (app/name).stat().st_size:
                raise ValueError('缺少兼容图标 '+name)

def select_icon():
    root=Path(__file__).resolve().parent
    with tempfile.TemporaryDirectory() as tmp:
        for src in ('EinkSend.icon','Fallback.xcassets'):
            out=Path(tmp)/src.split('.')[0]
            out.mkdir()
            result=subprocess.run(['xcrun','actool',str(root/src),'--compile',str(out),
                '--output-format','human-readable-text','--output-partial-info-plist',str(out/'out.plist'),
                '--app-icon','EinkSend','--target-device','iphone','--target-device','ipad',
                '--minimum-deployment-target','16.0','--platform','iphoneos'],
                stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=120)
            try:
                if result.returncode:
                    raise ValueError(next((x for x in result.stdout.decode(errors='replace').splitlines() if ': error: ' in x),'actool 导出失败'))
                verify_icons(out,'out.plist',src.endswith('.xcassets'))
            except (ValueError,OSError,plistlib.InvalidFileException) as exc:
                print(src,exc,flush=True)
                continue
            print('图标检查通过，使用'+('原生液态玻璃图标' if src.endswith('.icon') else '兼容图标（静态）'),flush=True)
            return src
    raise ValueError('两套图标都未通过检查，未安装')

if __name__=='__main__':
    select_icon()
