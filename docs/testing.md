# 复测指南

使用带 Swift 和 macOS SDK 的开发环境及 Python 3。常规回归使用独立库和命名粘贴板，测试内容均由代码生成。

~~~sh
make verify
make clean-check
make bench
make timing
bash tools/check.sh slow
SOAK_SECONDS=300 bash tools/check.sh soak
~~~

- verify 覆盖存储、过滤、迁移、异常退出、恢复、离屏布局和本机两进程同步。
- clean-check 在新目录中构建、安装、升级，验证镜像与二进制一致性。
- bench 覆盖 1 万、10 万短文本库、图片压力测试和 10 万混合记录同库对照。延迟只含查询至摘要返回，排除输入等待和显示。混合对照每组轮换 120 次，逐次检查两版的返回顺序。
- timing 测量独立进程启动和轮询到提交。未控制文件缓存。离屏测试不包含真实快捷键投递和前台应用焦点恢复。
- 可选的 tools/baseline.py 只适用于自行安装 Setapp 版 Paste 的 Mac，会读取本机历史统计。tools/idle.py 在有运行中的 Paste 时也会采集其 CPU、内存和磁盘计数。两者均不属于常规回归。

## 双 Mac 测试

测试前检查等待端可通过 SSH 登录、主机密钥已正确验证，且两端可通过局域网直接通信。第二个参数是等待端的可达地址。脚本会编译测试工具、分配私有临时目录并清理，不使用日常历史。不要在终端传入配对密钥。

~~~sh
bash tools/availability.sh my-second-mac
python3 tools/peercheck.py my-second-mac my-second-mac.local
~~~

预期覆盖双向短文本、PNG 解码、收藏板重命名与排序、断开测试连接、删除冲突、重启进程、8 MiB 负载在 2 MiB 处中断再续传、空库首次加入。请单独验证系统休眠、物理断网和实际应用粘贴。

## 开发期参考结果

在 M4 Pro 上，10 万条合成混合记录的高频词、低频词和顺序字符匹配查询 P95 分别为 1.22、34.99、36.45 毫秒。两台 Apple 芯片 Mac 在同一局域网进行两轮各 30 次短文本传输，P95 分别为 19.15 和 14.72 毫秒，包含 SSH 测试控制开销，不含剪贴板轮询与显示。该数据仅描述测试条件，不能预测其他 Mac、数据库或网络下的端到端耗时。
