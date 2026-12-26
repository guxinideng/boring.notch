#!/bin/zsh
# 在刘海里弹一条假的看看，不碰真的日历和提醒事项。
# 用法：zsh diy/demo.sh [soon|now|task]，不写就先「10 分钟后」再「现在开始」。
post() {
  osascript -l JavaScript -e "ObjC.import('Foundation'); \$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately('boringNotch.demo.$1', \$(), \$(), true)" >/dev/null
}
if [[ -n $1 ]]; then post "$1"; else post soon; sleep 23; post now; fi
