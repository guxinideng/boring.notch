# 发布和回滚共用的部分。不要单独运行。
REPO="${0:A:h:h}"
VERSIONS="${BN_VERSIONS:-$HOME/Downloads/boringNotch-versions}"
APP="/Applications/Boring Notch.app"
CURRENT="$VERSIONS/current.txt"

die() { print -u2 "✗ $1"; exit 1 }

current_version() { [[ -f $CURRENT ]] && cat "$CURRENT" || print "未知" }

app_running() { pgrep -f "^$APP/Contents/MacOS/" >/dev/null }

# 装上某个存档：先解压、检查好，再替换；新的起不来就自动换回原来的。
install_version() {
  local version="$1" zip="$VERSIONS/$1.zip"
  [[ -f $zip ]] || die "没有这个版本：$version"
  local tmp; tmp=$(mktemp -d "$VERSIONS/.tmp.XXXXXX") || die "无法创建临时文件夹"
  ditto -x -k "$zip" "$tmp/new" || { rm -rf "$tmp"; die "存档解压失败，没有改动现在的应用" }
  local new=("$tmp"/new/*.app(N))
  [[ ${#new} -eq 1 && -d "${new[1]}/Contents/MacOS" ]] || { rm -rf "$tmp"; die "存档内容不对，没有改动现在的应用" }

  if app_running; then
    osascript -e "tell application \"$APP\" to quit" >/dev/null 2>&1
    for i in {1..10}; do app_running || break; sleep 1; done
    app_running && { rm -rf "$tmp"; die "应用退不出来，没有改动。请先手动退出再试" }
  fi

  [[ -d $APP ]] && mv "$APP" "$tmp/old.app"
  if ! mv "${new[1]}" "$APP"; then
    [[ -d "$tmp/old.app" ]] && mv "$tmp/old.app" "$APP"
    rm -rf "$tmp"; die "替换失败，已恢复原来的版本"
  fi
  open -g "$APP"; sleep 5
  if ! app_running; then
    rm -rf "$APP"
    [[ -d "$tmp/old.app" ]] && mv "$tmp/old.app" "$APP" && open -g "$APP"
    rm -rf "$tmp"; die "$version 启动失败，已自动换回 $(current_version)"
  fi
  rm -rf "$tmp"
  print "$version" > "$CURRENT"
}
