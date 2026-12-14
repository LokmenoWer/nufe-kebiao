// localvpn 是南财课表本机校园连接器。业务流量只在本机内存和 zju-connect 之间转发。
package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"encoding/xml"
	"errors"
	"flag"
	"fmt"
	"html"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const appName = "nufe-campus"
const revokedReason = "设备已撤销"

type pairFile struct {
	Code     string `json:"code"`
	Platform string `json:"platform"`
	PairURL  string `json:"pair_url"`
}

type pairResponse struct {
	DeviceToken     string `json:"device_token"`
	DeviceID        string `json:"device_id"`
	TWFID           string `json:"twfid"`
	Server          string `json:"server"`
	Port            int    `json:"port"`
	KeepAliveURL    string `json:"keep_alive_url"`
	SocksHost       string `json:"socks_host"`
	SocksPort       int    `json:"socks_port"`
	SocksUsername   string `json:"socks_username"`
	SocksPassword   string `json:"socks_password"`
	SubscriptionURL string `json:"subscription_url"`
	HeartbeatURL    string `json:"heartbeat_url"`
	HeartbeatSecond int    `json:"heartbeat_seconds"`
}

type state struct {
	Pair          pairResponse `json:"pair"`
	ConnectorPath string       `json:"connector_path"`
	PairCodeHash  string       `json:"pair_code_hash,omitempty"`
	LastError     string       `json:"last_error,omitempty"`
}

type heartbeatReply struct {
	Active          bool   `json:"active"`
	Reason          string `json:"reason"`
	HeartbeatSecond int    `json:"heartbeat_seconds"`
}

var client = &http.Client{Timeout: 20 * time.Second}

func configDir() (string, error) {
	base, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	path := filepath.Join(base, appName)
	return path, os.MkdirAll(path, 0o700)
}

func statePath() (string, error) {
	dir, err := configDir()
	return filepath.Join(dir, "state.json"), err
}

func executableDir() string {
	path, err := os.Executable()
	if err != nil {
		return "."
	}
	return filepath.Dir(path)
}

func saveState(value *state) error {
	path, err := statePath()
	if err != nil {
		return err
	}
	raw, err := json.Marshal(value)
	if err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err = os.WriteFile(tmp, raw, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func loadState() (*state, error) {
	path, err := statePath()
	if err != nil {
		return nil, err
	}
	raw, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var value state
	if err = json.Unmarshal(raw, &value); err != nil || value.Pair.DeviceToken == "" {
		return nil, errors.New("本机配对文件无效，请重新下载配对包")
	}
	return &value, nil
}

func postJSON(url string, token string, body any, result any) error {
	raw, err := json.Marshal(body)
	if err != nil {
		return err
	}
	req, err := http.NewRequest(http.MethodPost, url, bytes.NewReader(raw))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := client.Do(req)
	if err != nil {
		return errors.New("连接网站失败，请检查网络")
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return err
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		var failure struct {
			Detail string `json:"detail"`
		}
		_ = json.Unmarshal(data, &failure)
		if failure.Detail != "" {
			return errors.New(failure.Detail)
		}
		return fmt.Errorf("网站返回 HTTP %d", resp.StatusCode)
	}
	return json.Unmarshal(data, result)
}

func readPairFile() (*pairFile, error) {
	name := "pair.json"
	raw, err := os.ReadFile(filepath.Join(executableDir(), name))
	if err != nil {
		raw, err = os.ReadFile(name)
	}
	if err != nil {
		return nil, errors.New("未找到 pair.json，请使用网站下载的完整配对包")
	}
	var file pairFile
	if err = json.Unmarshal(raw, &file); err != nil || file.Code == "" || file.PairURL == "" {
		return nil, errors.New("配对文件格式无效")
	}
	return &file, nil
}

func pairCodeFingerprint() string {
	file, err := readPairFile()
	if err != nil {
		return ""
	}
	return fmt.Sprintf("%x", sha256.Sum256([]byte(file.Code)))
}

func shouldTryPair(current *state) bool {
	if current == nil {
		return true
	}
	fingerprint := pairCodeFingerprint()
	return fingerprint != "" && (current.PairCodeHash == "" || fingerprint != current.PairCodeHash)
}

func redeem() (*state, error) {
	file, err := readPairFile()
	if err != nil {
		return nil, err
	}
	var reply pairResponse
	if err = postJSON(file.PairURL, "", map[string]string{"code": file.Code, "platform": file.Platform}, &reply); err != nil {
		return nil, err
	}
	if reply.DeviceToken == "" || reply.TWFID == "" || reply.SocksPassword == "" {
		return nil, errors.New("网站返回的配对信息不完整")
	}
	value := &state{Pair: reply, PairCodeHash: fmt.Sprintf("%x", sha256.Sum256([]byte(file.Code)))}
	if err = installConnector(value); err != nil {
		return nil, err
	}
	if err = saveState(value); err != nil {
		return nil, err
	}
	return value, nil
}

var redeemPair = redeem

func cacheUsedPair(current *state, err error) {
	if current == nil || err == nil ||
		(!strings.Contains(err.Error(), "已过期或已使用") && !strings.Contains(err.Error(), "已被使用")) {
		return
	}
	current.PairCodeHash = pairCodeFingerprint()
	if current.PairCodeHash != "" {
		_ = saveState(current)
	}
}

// 删除订阅会删除服务端设备，但旧 state.json 仍在本机。仅这种明确的删除状态
// 才使用新配对包恢复；服务器模式、暂停等其他 inactive 状态仍按原错误退出。
func recoverRevoked(reason string, current *state) (*state, error) {
	if reason != revokedReason || !shouldTryPair(current) {
		return nil, nil
	}
	value, err := redeemPair()
	if err != nil {
		cacheUsedPair(current, err)
		return nil, fmt.Errorf("设备已撤销，自动重新配对失败：%w", err)
	}
	return value, nil
}

func installConnector(value *state) error {
	suffix := ""
	if runtime.GOOS == "windows" {
		suffix = ".exe"
	}
	name := "zju-connect" + suffix
	source := filepath.Join(executableDir(), name)
	if _, err := os.Stat(source); err != nil {
		return errors.New("配对包缺少 zju-connect" + suffix)
	}
	dir, err := configDir()
	if err != nil {
		return err
	}
	destination := filepath.Join(dir, name)
	input, err := os.Open(source)
	if err != nil {
		return err
	}
	defer input.Close()
	output, err := os.OpenFile(destination, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o700)
	if err != nil {
		return err
	}
	if _, err = io.Copy(output, input); err != nil {
		output.Close()
		return err
	}
	if err = output.Close(); err != nil {
		return err
	}
	value.ConnectorPath = destination
	return nil
}

func availablePort(host string, wanted int) int {
	listener, err := net.Listen("tcp", net.JoinHostPort(host, strconv.Itoa(wanted)))
	if err == nil {
		listener.Close()
		return wanted
	}
	listener, err = net.Listen("tcp", net.JoinHostPort(host, "0"))
	if err != nil {
		return wanted
	}
	defer listener.Close()
	return listener.Addr().(*net.TCPAddr).Port
}

func validateSessionEndpoint(endpoint, twfid string) error {
	req, err := http.NewRequest(http.MethodGet, endpoint, nil)
	if err != nil {
		return err
	}
	req.Header.Set("Cookie", "TWFID="+twfid)
	req.Header.Set("User-Agent", "EasyConnect_windows")
	resp, err := client.Do(req)
	if err != nil {
		return errors.New("连接学校 VPN 失败，请检查网络")
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("学校 VPN 返回 HTTP %d", resp.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
	if err != nil {
		return err
	}
	var reply struct {
		ErrorCode int `xml:"ErrorCode"`
	}
	if err := xml.Unmarshal(data, &reply); err != nil {
		return errors.New("学校 VPN 登录态已失效，请重新登录学校 VPN并重新生成配对包")
	}
	if reply.ErrorCode != 0 {
		return fmt.Errorf("学校 VPN 登录态已失效，请重新登录学校 VPN并重新生成配对包（学校错误码 %d）", reply.ErrorCode)
	}
	return nil
}

func startTunnel(value *state, port int) (*exec.Cmd, chan error, error) {
	p := value.Pair
	endpoint := "https://" + net.JoinHostPort(p.Server, strconv.Itoa(p.Port)) + "/por/rclist.csp"
	if err := validateSessionEndpoint(endpoint, p.TWFID); err != nil {
		return nil, nil, err
	}
	args := []string{
		"-server", p.Server, "-port", strconv.Itoa(p.Port), "-twf-id", p.TWFID,
		"-disable-zju-config", "-skip-domain-resource", "-remote-dns-server", "auto",
		"-keep-alive-url", p.KeepAliveURL, "-disable-multi-line",
		"-socks-bind", net.JoinHostPort(p.SocksHost, strconv.Itoa(port)),
		"-socks-user", p.SocksUsername, "-socks-passwd", p.SocksPassword,
		"-http-bind", "", "-proxy-all",
	}
	cmd := exec.Command(value.ConnectorPath, args...)
	cmd.Stdout = io.Discard
	cmd.Stderr = io.Discard
	if err := cmd.Start(); err != nil {
		return nil, nil, errors.New("本机 VPN 组件启动失败")
	}
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	deadline := time.Now().Add(15 * time.Second)
	for time.Now().Before(deadline) {
		select {
		case <-done:
			return nil, nil, errors.New("学校 VPN 登录态已失效或组件已退出，请重新登录并配对")
		default:
		}
		connection, err := net.DialTimeout("tcp", net.JoinHostPort(p.SocksHost, strconv.Itoa(port)), 300*time.Millisecond)
		if err == nil {
			connection.Close()
			return cmd, done, nil
		}
		time.Sleep(200 * time.Millisecond)
	}
	_ = cmd.Process.Kill()
	return nil, nil, errors.New("本机校园 SOCKS5 启动超时")
}

func stopTunnel(cmd *exec.Cmd) {
	if cmd != nil && cmd.Process != nil {
		_ = cmd.Process.Kill()
	}
}

func heartbeat(value *state, port int, message string) (heartbeatReply, error) {
	var reply heartbeatReply
	ips := []string{}
	for _, host := range []string{value.Pair.Server} {
		resolved, err := net.LookupIP(host)
		if err == nil {
			for _, ip := range resolved {
				if ip.To4() != nil {
					ips = append(ips, ip.String())
				}
			}
		}
	}
	body := map[string]any{"port": port, "server_ips": ips, "error": message}
	err := postJSON(value.Pair.HeartbeatURL, value.Pair.DeviceToken, body, &reply)
	return reply, err
}

func writePID() (string, error) {
	dir, err := configDir()
	if err != nil {
		return "", err
	}
	path := filepath.Join(dir, "localvpn.pid")
	return path, os.WriteFile(path, []byte(strconv.Itoa(os.Getpid())), 0o600)
}

func run() error {
	value, err := loadState()
	if err != nil {
		return err
	}
	canRecoverWithPair := value != nil && shouldTryPair(value)
	if value == nil {
		value, err = redeem()
		if err != nil {
			return err
		}
		canRecoverWithPair = false
		fmt.Println("本机配对成功，正在建立学校 VPN…")
	}
	pidPath, err := writePID()
	if err != nil {
		return err
	}
	defer os.Remove(pidPath)
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	for {
		port := availablePort(value.Pair.SocksHost, value.Pair.SocksPort)
		value.Pair.SocksPort = port
		_ = saveState(value)
		cmd, done, err := startTunnel(value, port)
		if err != nil {
			if canRecoverWithPair {
				canRecoverWithPair = false
				pairPath := filepath.Join(executableDir(), "pair.json")
				if _, statErr := os.Stat(pairPath); statErr == nil {
					recovered, recoveryErr := redeemPair()
					if recoveryErr != nil {
						cacheUsedPair(value, recoveryErr)
						return fmt.Errorf("%v；自动重新配对失败：%w", err, recoveryErr)
					}
					value = recovered
					fmt.Println("旧连接已失效，已使用新配对包重新配对。")
					continue
				}
			}
			return err
		}
		reply, heartbeatErr := heartbeat(value, port, "")
		if heartbeatErr != nil || !reply.Active {
			stopTunnel(cmd)
			if heartbeatErr != nil {
				return heartbeatErr
			}
			recovered, recoveryErr := recoverRevoked(reply.Reason, value)
			if recoveryErr != nil {
				return recoveryErr
			}
			if recovered != nil {
				value = recovered
				canRecoverWithPair = false
				fmt.Println("旧设备已撤销，已使用新配对包重新配对。")
				continue
			}
			return errors.New(reply.Reason)
		}
		canRecoverWithPair = false
		fmt.Printf("校园 SOCKS5 已就绪：%s:%d。业务流量仅在本机转发。\n", value.Pair.SocksHost, port)
		seconds := reply.HeartbeatSecond
		if seconds < 10 {
			seconds = 30
		}
		ticker := time.NewTicker(time.Duration(seconds) * time.Second)
		restart := false
		for !restart {
			select {
			case <-ctx.Done():
				ticker.Stop()
				stopTunnel(cmd)
				return nil
			case <-done:
				ticker.Stop()
				value.LastError = "学校 VPN 连接中断，正在重连"
				_ = saveState(value)
				_, _ = heartbeat(value, port, value.LastError)
				restart = true
			case <-ticker.C:
				reply, err = heartbeat(value, port, "")
				if err != nil {
					value.LastError = "网站心跳暂时失败"
					_ = saveState(value)
					continue
				}
				if !reply.Active {
					ticker.Stop()
					stopTunnel(cmd)
					recovered, recoveryErr := recoverRevoked(reply.Reason, value)
					if recoveryErr != nil {
						return recoveryErr
					}
					if recovered != nil {
						value = recovered
						fmt.Println("旧设备已撤销，已使用新配对包重新配对。")
						restart = true
						continue
					}
					return errors.New(reply.Reason)
				}
				value.LastError = ""
			}
		}
		select {
		case <-ctx.Done():
			return nil
		case <-time.After(3 * time.Second):
		}
	}
}

func stop() error {
	dir, err := configDir()
	if err != nil {
		return err
	}
	raw, err := os.ReadFile(filepath.Join(dir, "localvpn.pid"))
	if err != nil {
		return errors.New("本机连接器当前未在运行")
	}
	pid, err := strconv.Atoi(string(raw))
	if err != nil {
		return errors.New("运行状态文件无效")
	}
	process, err := os.FindProcess(pid)
	if err != nil {
		return err
	}
	_ = process.Signal(os.Interrupt)
	if runtime.GOOS == "windows" {
		_ = process.Kill()
	}
	return nil
}

func installAutostart() error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	switch runtime.GOOS {
	case "windows":
		return exec.Command("reg", "ADD", `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`, "/v", appName,
			"/t", "REG_SZ", "/d", strconv.Quote(exe), "/f").Run()
	case "darwin":
		path := filepath.Join(os.Getenv("HOME"), "Library", "LaunchAgents", "wiki.nufe.campus.plist")
		if err = os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			return err
		}
		plist := `<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Label</key><string>wiki.nufe.campus</string><key>ProgramArguments</key><array><string>` + html.EscapeString(exe) + `</string></array><key>RunAtLoad</key><true/></dict></plist>`
		if err = os.WriteFile(path, []byte(plist), 0o600); err != nil {
			return err
		}
		return exec.Command("launchctl", "load", path).Run()
	case "linux":
		path := filepath.Join(os.Getenv("HOME"), ".config", "systemd", "user", appName+".service")
		if err = os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			return err
		}
		unit := "[Unit]\nDescription=NUFE Campus Local VPN\n[Service]\nExecStart=" + strconv.Quote(exe) + "\nRestart=on-failure\n[Install]\nWantedBy=default.target\n"
		if err = os.WriteFile(path, []byte(unit), 0o600); err != nil {
			return err
		}
		if output, commandErr := exec.Command("systemctl", "--user", "enable", path).CombinedOutput(); commandErr != nil {
			return fmt.Errorf("启用用户服务失败：%s", strings.TrimSpace(string(output)))
		}
		return nil
	default:
		return errors.New("当前平台暂不支持开机自启")
	}
}

func main() {
	status := flag.Bool("status", false, "查看配对状态")
	stopFlag := flag.Bool("stop", false, "停止本机连接器")
	install := flag.Bool("install", false, "安装开机自启")
	flag.Parse()
	if *status {
		value, err := loadState()
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		if value == nil {
			fmt.Println("尚未配对")
		} else {
			fmt.Printf("设备 %s，校园 SOCKS5 端口 %d", value.Pair.DeviceID, value.Pair.SocksPort)
			if value.LastError != "" {
				fmt.Printf("，状态：%s", value.LastError)
			}
			fmt.Println()
		}
		return
	}
	var err error
	if *stopFlag {
		err = stop()
	} else if *install {
		err = installAutostart()
	} else {
		err = run()
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
