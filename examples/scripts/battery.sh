#!/bin/bash

# [railgun]
# title = "バッテリー残量"
# mode = "inline"
# refreshTime = "1m"
# packageName = "System"
# icon = "🔋"

pmset -g batt | grep -Eo '[0-9]+%' || echo "バッテリーなし"
