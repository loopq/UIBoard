---
format: uiboard-review/2
created: 2026-12-11T11:30:00+08:00
image: runtime.png
size: 2390x2400
frames:
  - frame: A
    offset: 0,0
    size: 1080x2400
    source: adb
    device: Pixel 7 (37091JEHN)
    density: 420
  - frame: B
    offset: 1145,0
    size: 1080x2340
    source: ios
    device: iPhone 16 (测试机) (iPhone17,3)
    scale: 2.88
  - frame: C
    offset: 2290,0
    size: 100x200
---

# UI Review

## #1

- frame: A
- rect: 96,412,888,180
- dp: 36.6,157.0,338.3,68.6
- crop: crops/1.png @ 0,304

Android 上偏高。

## #2

- frame: B
- rect: 288,576,144,72
- pt: 100.0,200.0,50.0,25.0
- crop: crops/2.png @ 180,468

iOS 上偏高。

## #3

- frame: C
- rect: 50,60,0,0
- crop: crops/3.png @ 40,50

贴图没有设备信息。
