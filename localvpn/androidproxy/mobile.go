// Package mobile exposes the userspace EasyConnect stack to Android. The app runs it
// in a dedicated :localvpn process; StopProxy is followed by process termination.
package mobile

import (
	"context"
	"errors"
	"net"
	"strconv"
	"sync"
	"time"

	"github.com/mythologyli/zju-connect/client/easyconnect"
	"github.com/mythologyli/zju-connect/dial"
	"github.com/mythologyli/zju-connect/internal/hook_func"
	"github.com/mythologyli/zju-connect/log"
	"github.com/mythologyli/zju-connect/resolve"
	"github.com/mythologyli/zju-connect/service"
	"github.com/mythologyli/zju-connect/stack/gvisor"
	"github.com/mythologyli/zju-connect/underlay"
)

var mu sync.Mutex
var started bool

// StartProxy returns an empty string on success. It deliberately accepts a TWFID
// instead of a password; the website has already completed MFA for this session.
func StartProxy(server string, port int, twfid, keepAliveURL, bindAddress, username, password string) string {
	mu.Lock()
	if started {
		mu.Unlock()
		return "本机校园代理已经启动"
	}
	started = true
	mu.Unlock()
	if err := start(server, port, twfid, keepAliveURL, bindAddress, username, password); err != nil {
		mu.Lock()
		started = false
		mu.Unlock()
		return err.Error()
	}
	return ""
}

func start(server string, port int, twfid, keepAliveURL, bindAddress, username, password string) error {
	log.Init()
	underlayDialer, err := underlay.New(underlay.Options{AutoDetect: false})
	if err != nil {
		return errors.New("创建本机网络连接器失败")
	}
	vpnClient := easyconnect.NewClient(easyconnect.Options{
		Server:         net.JoinHostPort(server, strconv.Itoa(port)),
		SessionID:      twfid,
		TestMultiLine:  false,
		Resources:      easyconnect.ResourceOptions{Fetch: true, IncludeDomains: false},
		UnderlayDialer: underlayDialer,
	})
	if err = vpnClient.Setup(); err != nil {
		vpnClient.Close()
		_ = underlayDialer.Close()
		return errors.New("学校 VPN 登录态已失效，请重新登录并配对")
	}
	hook_func.RegisterTerminalFunc("CloseVPNClient", func(context.Context) error {
		vpnClient.Close()
		return nil
	})
	hook_func.RegisterTerminalFunc("CloseUnderlay", func(context.Context) error {
		return underlayDialer.Close()
	})
	ipResources, _ := vpnClient.IPResources()
	domainResources, _ := vpnClient.DomainResources()
	dnsResource, _ := vpnClient.DNSResource()
	vpnStack, err := gvisor.NewStack(vpnClient)
	if err != nil {
		hook_func.ExecTerminalFunc(context.Background())
		return errors.New("建立本机 VPN 协议栈失败")
	}
	remoteDNS, dnsErr := vpnClient.DNSServer()
	useRemoteDNS := dnsErr == nil
	if !useRemoteDNS {
		remoteDNS = "10.10.0.21"
	}
	resolver := resolve.NewResolver(vpnStack, remoteDNS, "114.114.114.114", 3600,
		domainResources, dnsResource, useRemoteDNS)
	hook_func.RegisterTerminalFunc("CloseResolver", func(context.Context) error {
		resolver.Close()
		return nil
	})
	localResolver := service.NewDnsServer(resolver, []string{remoteDNS, "114.114.114.114"})
	vpnStack.SetupResolve(localResolver)
	vpnStack.SetupIPPool(resolver.IPPool)
	go vpnStack.Run()
	vpnDialer := dial.NewDialer(vpnStack, resolver, ipResources, true, "")
	go service.ServeSocks5(bindAddress, vpnDialer, resolver, username, password)
	keepAliveContext, cancel := context.WithCancel(context.Background())
	hook_func.RegisterTerminalFunc("CloseKeepAlive", func(context.Context) error {
		cancel()
		return nil
	})
	go service.KeepAlive(keepAliveContext, resolver, vpnDialer, keepAliveURL)
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		connection, dialErr := net.DialTimeout("tcp", bindAddress, 200*time.Millisecond)
		if dialErr == nil {
			_ = connection.Close()
			return nil
		}
		time.Sleep(150 * time.Millisecond)
	}
	hook_func.ExecTerminalFunc(context.Background())
	return errors.New("本机校园 SOCKS5 启动超时")
}

// StopProxy closes the listener, keepalive, resolver, VPN client and underlay.
func StopProxy() {
	hook_func.ExecTerminalFunc(context.Background())
	mu.Lock()
	started = false
	mu.Unlock()
}
