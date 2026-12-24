#!/bin/bash
# 动画画面太吃模拟器，不走 XCUITest：带环境变量启动，直接截屏并记下声音状态
D=$1; O=/tmp/shots; mkdir -p $O; B=com.suanran.linterm
xcrun simctl install $D dd/Build/Products/Debug-iphonesimulator/LinTerm.app
go() { # 名字 等几秒 变量...
  local n=$1 w=$2; shift 2; rm -f /tmp/st-$n
  xcrun simctl terminate $D $B 2>/dev/null
  env SIMCTL_CHILD_RESET=1 SIMCTL_CHILD_FX=1 SIMCTL_CHILD_STATUS=/tmp/st-$n "$@" xcrun simctl launch $D $B >/dev/null
  sleep $w; xcrun simctl io $D screenshot $O/$n.png >/dev/null 2>&1; sleep 3; xcrun simctl io $D screenshot $O/$n-b.png >/dev/null 2>&1
  echo "error: $n $(cat /tmp/st-$n)" >> /tmp/t1.log
}
R() { echo "SIMCTL_CHILD_FXJSON={\"mode\":\"$1\",\"rain\":{\"f\":$2,\"p\":$3,\"a\":$4},\"fire\":{\"s\":$5,\"c\":$6,\"t\":$7},\"size\":1,\"bang\":-1,\"mix\":$8,\"auto\":false}"; }
go 60-default 40
go 61-panel-fire 25 "$(R fire 2 3 5 10 2 0 false)" SIMCTL_CHILD_PANEL=1
go 62-panel-rain 25 "$(R rain 3 2 5 0 0 0 false)" SIMCTL_CHILD_PANEL=1 SIMCTL_CHILD_LOUD=1
go 63-rain-cream 20 "$(R rain 3 2 5 0 0 0 false)"
go 64-rain-black 20 "$(R rain 2 1 1 0 0 0 false)" SIMCTL_CHILD_SKIN=black
go 65-ham-black 20 "$(R fire 2 1 1 24 0 0 false)" SIMCTL_CHILD_SKIN=black
go 66-terminal 20 "$(R rain 2 1 1 0 0 0 false)" SIMCTL_CHILD_TERMINAL=1
xcrun simctl spawn $D log show --last 6m --predicate 'process == "LinTerm"' --style compact 2>/dev/null | grep -iE "fault|crash|fatal" | head -20 > /tmp/t9.log
xcrun simctl launch $D com.apple.mobilesafari >/dev/null; sleep 5; xcrun simctl launch $D $B >/dev/null; sleep 8; xcrun simctl io $D screenshot $O/67-resume.png
echo "error: resume $(cat /tmp/st-66-terminal)" >> /tmp/t1.log
