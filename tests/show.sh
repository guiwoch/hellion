#!/bin/sh
# a real conversation on the engine, in your own nvim; by default the last one held in this folder, else the last of all
here=$(cd "$(dirname "$0")" && pwd)
all="$HOME/.claude/projects"
file=${1:-$(ls -t "$all/$(pwd | tr /. --)"/*.jsonl 2>/dev/null | head -1)}
file=${file:-$(ls -t "$all"/*/*.jsonl | head -1)}
TRANSCRIPT=$file exec nvim -n -c "luafile $here/show.lua"
