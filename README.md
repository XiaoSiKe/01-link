<h1 align="center">🔗 零一畅联</h1>

<p align="center"><strong>01 Link</strong><br><em>稳定连接，自由探索。</em></p>

<p align="center">在福州大学（FZU）校园网下，排查 ChatGPT 新对话加载失败、Codex 回复断流和麦克风听写转写失败。</p>

<p align="center">
  <a href="#先做一次检查">快速检查</a> ·
  <a href="docs/guide.md">配置与回退</a> ·
  <a href="docs/voice.md">语音转写</a> ·
  <a href="docs/evidence.md">实测记录</a> ·
  <a href="https://github.com/XiaoSiKe/01-link/releases">下载</a>
</p>

> [!IMPORTANT]
> 适用于 macOS、Clash Verge Rev 服务模式和已有的可用订阅。网络检查需要规则模式、TUN 和混合端口。项目不提供节点、账号或订阅，与福州大学及 OpenAI 均无隶属关系。
>
> 先测再改。诊断命令不会切换节点、写入系统代理或读取订阅文件。无需上传日志、录音或配置。

## 先做一次检查

**旧对话还能用，新对话却卡住？** 已建立的连接可能还在工作。零一畅联会另建连接，对照域名、本机代理和真实 IPv6 地址，并核对每个请求实际走了哪条路。

在终端运行以下命令。需要 Python 3.9 或更新版本，无需安装第三方 Python 包。

```sh
git clone https://github.com/XiaoSiKe/01-link.git
cd 01-link
python3 -B link.py check
```

也可以[下载 ZIP](https://github.com/XiaoSiKe/01-link/archive/refs/heads/main.zip)，解压后在含有 `link.py` 的目录里运行最后一条命令。

| 看到什么 | 先做什么 |
| --- | --- |
| 福大主页、教务处也打不开 | 先看 Wi-Fi、校园网认证和站点状态，确认学校域名直连 |
| 域名能通，真实 IPv6 失败 | 检查出口是否拒绝 IPv6 目标，再试[当前订阅扩展](docs/guide.md#订阅扩展) |
| 本机代理能通，应用偶发断连 | 先核对应用是否使用系统代理，再试[按域名配置 PAC](docs/guide.md#系统代理) |
| 回复到一半停住 | 运行 `python3 -B link.py check --hold 120`，比较两分钟内能否复用连接 |
| 能录音，停下后没有文字 | 运行 `python3 -B link.py voice --minutes 15`，按[听写指南](docs/voice.md)区分录音、网络和回填问题 |

`check` 会访问福大和 OpenAI 相关的公开路径，不带登录凭据。检查到的 401、404 只有在指定路径、证书和路由均符合预期时才算通过。没有可验证的 IPv6 记录时会明确显示「未测」。

## 哪些改动有用

在一次可复现的故障中，服务端能按域名连接 IPv4，却拒绝直接传入的 IPv6 目标。浏览器按域名访问成功，应用使用真实 IPv6 地址新建连接时却在 TLS 握手阶段断开。

| 同一出口、同四个目标 | HTTPS 握手并收到预期响应 |
| --- | ---: |
| 使用原配置 | 0 / 4 |
| 加载本项目扩展后 | 4 / 4 |

[订阅扩展](clash/01-link.js)让福大域名优先直连，并在能读到 TLS 域名时用它重设目标。**这会影响其他符合条件的 HTTPS 网站**，只需要校园直连时可关闭这项改动。已有可用配置、检查结果正常时可以保持原样。

[可选 PAC](clash/openai.pac)让支持系统代理的应用优先把指定域名交给本机 Clash。它会跟随所选网络服务，换 Wi-Fi 后也可能生效。已有 PAC 的用户请先看[使用范围和回退方法](docs/guide.md)。

## 如何确认恢复

1. 在浏览器打开[福大主页](https://www.fzu.edu.cn/)和[教务处](https://jwch.fzu.edu.cn/)，确认仍能直连。
2. 新开一个 ChatGPT 对话，确认设置能加载。再看 Codex 的长回复能否持续输出。
3. 点击麦克风，说一句不含隐私的短句，停止录音。**输入框里出现可编辑文字**才算这次听写成功。不必发送。

本项目不会替你录音或调用付费转写接口。HTTPS 检查无法证明 WebSocket 已升级、模型回复完整或语音转写成功。详细边界见[测试与复现](docs/evidence.md)。

## 反馈问题

提交 [Issue](https://github.com/XiaoSiKe/01-link/issues) 时，只需写系统与应用版本、在哪一步失败、是否只在校园网出现，以及检查结果中的错误类型。请勿粘贴完整日志、节点名称、订阅链接、校园账号、IP 地址、录音或聊天内容。
