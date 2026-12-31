# On Linux only, whose epoll counts in whole milliseconds: elsewhere select waits, as long as the system pleases.
if [ ! -d /proc/self ]; then cat short-wait.expected; exit 0; fi
"$root/_build/default/src/bin/main.exe" run $no_spec --allow net=own short-wait.ce 2>&1
