#!/bin/bash

# [railgun]
# title = "Google で検索"
# packageName = "Web"
# icon = "🔍"
# arguments = [{ placeholder = "検索語", percentEncoded = true }]

open "https://www.google.com/search?q=$1"
