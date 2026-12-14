#!/usr/bin/env bash
# start.sh が起動した generate.py / server.py を停止する
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for name in generate server; do
  pidfile="${DIR}/logs/${name}.pid"
  if [ -f "${pidfile}" ] && kill -0 "$(cat "${pidfile}")" 2>/dev/null; then
    kill "$(cat "${pidfile}")" && echo "stopped ${name} (PID $(cat "${pidfile}"))"
  fi
  rm -f "${pidfile}"
done
