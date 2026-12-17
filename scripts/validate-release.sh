#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
app="${1:?用法：validate-release.sh 应用路径 [appcast路径 压缩包路径 Sparkle工具目录]}"
feed="${2:-}"
archive="${3:-}"
tools="${4:-$root/build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin}"
python3 "$root/scripts/sign-app.py" "$app" --verify
cli="$root/build/bin/diskit-dev"
[[ -x "$cli" ]] || { echo '缺少命令行工具' >&2; exit 1; }
python3 "$root/scripts/package-cli.py" --verify "$root/build/bin"
lipo "$cli" -verify_arch arm64
lipo "$cli" -verify_arch x86_64
codesign --verify --strict --verbose=2 "$cli"
echo '命令行工具：arm64 + x86_64，签名有效'
if [[ -n "$feed" ]]; then
  [[ -x "$tools/sign_update" ]] || { echo '缺少 Sparkle 验签工具' >&2; exit 1; }
  account="${SPARKLE_ACCOUNT:-com.seaony.Moni}"
  expected_key="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$app/Contents/Info.plist")"
  # 发版 Runner 的会话里 Sparkle 工具直接读钥匙串会报 -25308：用 security 取出私钥经管道喂给它，和共用发版脚本一样
  sparkle_key() { security find-generic-password -a "$account" -s https://sparkle-project.org -w; }
  sparkle_key | "$tools/sign_update" --ed-key-file - --verify "$feed"
  signature="$(python3 - "$feed" <<'PY'
import sys, xml.etree.ElementTree as E
root=E.parse(sys.argv[1]).getroot()
items=root.findall('./channel/item')
if len(items)!=1: raise SystemExit('发布验收需要恰好一个版本')
print(items[0].find('enclosure').attrib['{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature'])
PY
)"
  sparkle_key | "$tools/sign_update" --ed-key-file - --verify "$archive" "$signature"
  # 再用 App 里写的公钥验一次：签名密钥和 App 公钥对不上（用户装不上更新）会在这里失败
  xcrun swift "$root/scripts/verify-sparkle-signature.swift" "$expected_key" "$signature" "$archive"
fi
python3 "$root/scripts/validate-release.py" "$app" "$feed" "$archive"
