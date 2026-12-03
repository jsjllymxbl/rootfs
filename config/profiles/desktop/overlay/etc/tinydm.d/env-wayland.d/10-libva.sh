# 显式设置 libva 驱动
export LIBVA_DRIVER_NAME=msm

# Firefox 的媒体解码跑在 RDD 子进程里，默认沙箱看不到解码器和 VA 驱动要用的设备节点，
# 关闭沙盒以支持 VA-API 硬解解码
export MOZ_DISABLE_RDD_SANDBOX=1
