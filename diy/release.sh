#!/bin/zsh
# 发布一个新版本：编译 → 测试 → 存源码（git 提交和标签）→ 存应用 → 装上。
# 用法：zsh diy/release.sh "BN-013 这次改了什么"（编号要先登记在 diy/FEATURES.md）
# 任何一步失败都会停下，正在用的应用不受影响。
source "${0:A:h}/common.sh"
cd "$REPO" || exit 1
note="$1"; [[ -n $note ]] || die '请写上这次改了什么，例如：zsh diy/release.sh "BN-013 进度条加波形"'
ids=(${(f)"$(grep -oE 'BN-[0-9]{3}' <<< "$note")"})
[[ ${#ids} -gt 0 ]] || die "说明里要写编号，例如 BN-013"
for id in $ids; do
  grep -q "^| $id |" diy/FEATURES.md || die "$id 还没登记在 diy/FEATURES.md"
done
[[ $(git branch --show-current) == diy ]] || die "当前不在 diy 分支"
last=$(git tag -l 'diy-v*' | sed 's/diy-v//' | sort -n | tail -1)
[[ -n $(git status --porcelain) || -z $last || -n $(git log --oneline "diy-v$last..HEAD") ]] || die "没有改动，不需要发布"
number=$(( ${last:-0} + 1 )); version="diy-v$number"
build="${BN_BUILD:-$HOME/Library/Caches/boringNotch-diy}"; mkdir -p "$build" "$VERSIONS"
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}')
[[ -n $identity ]] || die "找不到签名证书"
flags=(-project boringNotch.xcodeproj -scheme boringNotch -destination 'platform=macOS,arch=arm64'
  -derivedDataPath "$build" -skipMacroValidation ONLY_ACTIVE_ARCH=YES ARCHS=arm64
  COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= "CODE_SIGN_IDENTITY=$identity"
  "MARKETING_VERSION=2.8-diy.$number"
  BN_PERSONAL=YES) # 自己用的那版，不显示「更多调整」

print "→ 编译 $version"
xcodebuild build -configuration Release $flags > "$build/build.log" 2>&1 \
  || { grep 'error:' "$build/build.log" | sort -u | head; die "编译失败，详见 $build/build.log" }
print "→ 测试"
xcodebuild test $flags > "$build/test.log" 2>&1 \
  || { grep -E "error:|failed on" "$build/test.log" | sort -u | head; die "测试没通过，详见 $build/test.log" }

app="$build/Build/Products/Release/Boring Notch.app"
codesign --verify --deep --strict "$app" || die "签名检查没通过"
print "→ 存档"
ditto -c -k --keepParent "$app" "$VERSIONS/$version.zip.part" || die "应用存档失败"

# 在「版本记录」标题下面插入这一版
python3 -I - diy/PLAN.md "$version" "$(date '+%Y-%m-%d %H:%M')" "$note" <<'PY' || die "写版本记录失败"
import sys
path, version, when, note = sys.argv[1:]
text = open(path).read(); mark = "<!-- 新版本写在这行下面 -->\n"
assert text.count(mark) == 1
open(path, "w").write(text.replace(mark, f"{mark}- **{version}**（{when}）{note}\n"))
PY
git add -A && git commit -q -m "$version: $note" -m "${BN_TRAILER:-}" && git tag "$version" || die "源码提交失败"
mv "$VERSIONS/$version.zip.part" "$VERSIONS/$version.zip"

print "→ 装上"
install_version "$version"
print "✓ 已换上 $version：$note"
print "  不满意就运行：zsh ${(q)REPO}/diy/rollback.sh"
