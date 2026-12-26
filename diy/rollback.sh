#!/bin/zsh
# 回滚应用。只换应用，不动源码，所以来回切换都安全。
# 用法：zsh diy/rollback.sh          列出所有版本
#       zsh diy/rollback.sh prev     退回上一版
#       zsh diy/rollback.sh diy-v3   换到指定版本
source "${0:A:h}/common.sh"
# 按存档时间排，最新的在最后
versions=("$VERSIONS"/*.zip(N.Om:t:r)); now=$(current_version)
[[ ${#versions} -gt 0 ]] || die "还没有任何存档"

if [[ -z $1 ]]; then
  for v in $versions; do
    note=$(git -C "$REPO" log -1 --format=%s "$v" -- 2>/dev/null)
    print "$([[ $v == $now ]] && print '▶' || print ' ') $v  ${note#*: }"
  done
  print "\n退回上一版：zsh ${(q)REPO}/diy/rollback.sh prev"
  exit
fi

target="$1"
if [[ $target == prev ]]; then
  i=${versions[(Ie)$now]}
  (( i > 0 )) || die "不知道现在是哪一版，请直接写版本号"
  (( i > 1 )) || die "已经是最早的版本了"
  target=${versions[i-1]}
fi
[[ $target == $now ]] && print "→ 记录上现在就是 $target，重新装一次"
install_version "$target"
print "✓ 已从 $now 换到 $target"
