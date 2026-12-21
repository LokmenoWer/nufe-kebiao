# 本地抢课助手

最终用户在网页“抢课 → 本地高速助手”下载个人配对包，完整解压后运行即可，不需要安装任何语言运行库或浏览器驱动。

- Windows：运行 `selection-helper.exe`
- macOS / Linux：运行 `启动助手.command`，或在解压目录执行 `./selection-helper`
- 配置文件必须命名为 `selection-helper.json` 并与程序放在同一目录
- 日志写入同目录的 `selection-helper.log`，不会记录配对令牌或学校 Cookie
- 每次下载配对包都会作废旧令牌；网页可主动解绑
- 运行期间按 `r` + 回车（或直接回车），或在网页端点击“立即同步抢课方案”，即可主动刷新方案状态，无需重启助手

## 构建

构建机器需要 Go 1.22+，最终用户不需要。执行：

```bash
assistant/build.sh
```

产物位于 `assistant/dist/`：Windows amd64、macOS arm64/amd64、Linux amd64/arm64，均为 `CGO_ENABLED=0` 的静态可执行文件。部署脚本会在本机有 Go 时自动为本次提交构建并同步这些产物。

```bash
cd assistant
go test ./...
go vet ./...
```

助手与服务器通过原子认领互斥执行。学校请求编号、重试状态和执行事件会回传服务器，异常退出后由服务器恢复计划。本机需要能直连学校教务系统；仅限内网访问时，需先在本机连接学校 VPN。
