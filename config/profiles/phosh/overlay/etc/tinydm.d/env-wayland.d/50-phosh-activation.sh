# 未来删除！
# Phosh 0.59 的 app-failed 判断仍只有 5 秒超时，弱设备上启动慢的应用会被误报。
# app-activation 调试标志只把该超时提高到 30 秒，无其它副作用。
export PHOSH_DEBUG=app-activation
