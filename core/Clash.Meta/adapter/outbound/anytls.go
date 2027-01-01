package outbound

import (
	"context"
	"errors"
	"net"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	N "github.com/metacubex/mihomo/common/net"
	"github.com/metacubex/mihomo/component/proxydialer"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/transport/anytls"
	"github.com/metacubex/mihomo/transport/vmess"

	M "github.com/metacubex/sing/common/metadata"
)

const DefaultAnyTLSMultiplexMaxStreams = 16

var (
	anyTLSMultiplexDefault    atomic.Bool
	anyTLSMultiplexMaxStreams atomic.Int64
)

func init() {
	anyTLSMultiplexDefault.Store(true)
	anyTLSMultiplexMaxStreams.Store(DefaultAnyTLSMultiplexMaxStreams)
}

// SetAnyTLSMultiplexDefaults applies the top-level anytls-multiplex and
// anytls-multiplex-max-streams settings to AnyTLS proxies parsed afterwards.
func SetAnyTLSMultiplexDefaults(enabled bool, maxStreams int) {
	anyTLSMultiplexDefault.Store(enabled)
	if maxStreams <= 0 {
		maxStreams = DefaultAnyTLSMultiplexMaxStreams
	}
	anyTLSMultiplexMaxStreams.Store(int64(maxStreams))
}

func AnyTLSMultiplexDefaults() (enabled bool, maxStreams int) {
	enabled = anyTLSMultiplexDefault.Load()
	maxStreams = int(anyTLSMultiplexMaxStreams.Load())
	if maxStreams <= 0 {
		maxStreams = DefaultAnyTLSMultiplexMaxStreams
	}
	return enabled, maxStreams
}

func anyTLSMultiplexSettings(option AnyTLSOption) (multiplex bool, maxStreams int) {
	multiplex, maxStreams = AnyTLSMultiplexDefaults()
	if option.Multiplex {
		multiplex = true
	}
	if option.MultiplexMaxStreams > 0 {
		maxStreams = option.MultiplexMaxStreams
	}
	return multiplex, maxStreams
}

type AnyTLS struct {
	*Base
	client *anytls.Client
	option *AnyTLSOption
}

type AnyTLSOption struct {
	BasicOption
	Name                     string           `proxy:"name"`
	Server                   string           `proxy:"server"`
	Port                     int              `proxy:"port"`
	Password                 string           `proxy:"password"`
	ALPN                     []string         `proxy:"alpn,omitempty"`
	SNI                      string           `proxy:"sni,omitempty"`
	ECHOpts                  ECHOptions       `proxy:"ech-opts,omitempty"`
	ShadowTLSOpts            ShadowTLSOptions `proxy:"shadow-tls-opts,omitempty"`
	RestlsOpts               RestlsOptions    `proxy:"restls-opts,omitempty"`
	JLSOpts                  JLSOptions       `proxy:"jls-opts,omitempty"`
	ClientFingerprint        string           `proxy:"client-fingerprint,omitempty"`
	SkipCertVerify           bool             `proxy:"skip-cert-verify,omitempty"`
	NameCertVerify           string           `proxy:"name-cert-verify,omitempty"`
	Fingerprint              string           `proxy:"fingerprint,omitempty"`
	Certificate              string           `proxy:"certificate,omitempty"`
	PrivateKey               string           `proxy:"private-key,omitempty"`
	UDP                      bool             `proxy:"udp,omitempty"`
	ClientMetadata           string           `proxy:"client-metadata,omitempty"`
	IdleSessionCheckInterval int              `proxy:"idle-session-check-interval,omitempty"`
	IdleSessionTimeout       int              `proxy:"idle-session-timeout,omitempty"`
	MinIdleSession           int              `proxy:"min-idle-session,omitempty"`
	DisableReuse             bool             `proxy:"disable-reuse,omitempty"`
	Multiplex                bool             `proxy:"multiplex,omitempty"`
	MultiplexMaxStreams      int              `proxy:"multiplex-max-streams,omitempty"`
	MaxStreamsPerSession     int              `proxy:"max-streams-per-session,omitempty"`
	MaxStreamQueueBytes      int64            `proxy:"max-stream-queue-bytes,omitempty"`
	MaxSessionBufferedBytes  int64            `proxy:"max-session-buffered-bytes,omitempty"`
	MaxOutboundQueueBytes    int64            `proxy:"max-outbound-queue-bytes,omitempty"`
	MaxQueueItems            int              `proxy:"max-queue-items,omitempty"`
	GlobalBufferBytes        int64            `proxy:"global-buffer-bytes,omitempty"`
}

func (t *AnyTLS) DialContext(ctx context.Context, metadata *C.Metadata) (_ C.Conn, err error) {
	c, err := t.client.CreateProxy(ctx, M.ParseSocksaddrHostPort(metadata.String(), metadata.DstPort))
	if err != nil {
		return nil, err
	}
	return NewConn(c, t), nil
}

func (t *AnyTLS) ListenPacketContext(ctx context.Context, metadata *C.Metadata) (_ C.PacketConn, err error) {
	if err = t.ResolveUDP(ctx, metadata); err != nil {
		return nil, err
	}

	// create uot on tcp with datagram-aware bounded queues
	destination := M.SocksaddrFromNet(metadata.UDPAddr())
	pc, err := t.client.CreatePacketConn(ctx, destination)
	if err != nil {
		return nil, err
	}
	return NewPacketConn(N.NewThreadSafePacketConn(pc), t), nil
}

// SupportUOT implements C.ProxyAdapter
func (t *AnyTLS) SupportUOT() bool {
	return true
}

// ProxyInfo implements C.ProxyAdapter
func (t *AnyTLS) ProxyInfo() C.ProxyInfo {
	info := t.Base.ProxyInfo()
	info.DialerProxy = t.option.DialerProxy
	return info
}

// Close implements C.ProxyAdapter
func (t *AnyTLS) Close() error {
	return t.client.Close()
}

func NewAnyTLS(option AnyTLSOption) (*AnyTLS, error) {
	addr := net.JoinHostPort(option.Server, strconv.Itoa(option.Port))
	outbound := &AnyTLS{
		Base: NewBase(BaseOption{
			Name:         option.Name,
			Addr:         addr,
			Type:         C.AnyTLS,
			ProviderName: option.ProviderName,
			UDP:          option.UDP,
			TFO:          option.TFO,
			MPTCP:        option.MPTCP,
			Interface:    option.Interface,
			RoutingMark:  option.RoutingMark,
			Prefer:       option.IPVersion,
		}),
		option: &option,
	}
	outbound.dialer = option.NewDialer(outbound.DialOptions())
	singDialer := proxydialer.NewSingDialer(outbound.dialer)

	multiplex, multiplexMaxStreams := anyTLSMultiplexSettings(option)

	tOption := anytls.ClientConfig{
		Password:                 option.Password,
		Server:                   M.ParseSocksaddrHostPort(option.Server, uint16(option.Port)),
		Dialer:                   singDialer,
		ClientMetadata:           option.ClientMetadata,
		IdleSessionCheckInterval: time.Duration(option.IdleSessionCheckInterval) * time.Second,
		IdleSessionTimeout:       time.Duration(option.IdleSessionTimeout) * time.Second,
		MinIdleSession:           option.MinIdleSession,
		DisableReuse:             option.DisableReuse,
		Multiplex:                multiplex,
		MultiplexMaxStreams:      multiplexMaxStreams,
		MaxStreamsPerSession:     option.MaxStreamsPerSession,
		MaxStreamQueueBytes:      option.MaxStreamQueueBytes,
		MaxSessionBufferedBytes:  option.MaxSessionBufferedBytes,
		MaxOutboundQueueBytes:    option.MaxOutboundQueueBytes,
		MaxQueueItems:            option.MaxQueueItems,
		GlobalBufferBytes:        option.GlobalBufferBytes,
	}
	echConfig, err := option.ECHOpts.Parse()
	if err != nil {
		return nil, err
	}
	shadowTLSConfig, err := option.ShadowTLSOpts.Parse()
	if err != nil {
		return nil, err
	}
	restlsConfig, err := option.RestlsOpts.Parse(option.SNI, option.ClientFingerprint)
	if err != nil {
		return nil, err
	}
	jlsConfig, err := option.JLSOpts.Parse()
	if err != nil {
		return nil, err
	}
	securityModes := make([]string, 0, 3)
	if shadowTLSConfig != nil {
		securityModes = append(securityModes, "ShadowTLS")
	}
	if restlsConfig != nil {
		securityModes = append(securityModes, "Restls")
	}
	if jlsConfig != nil {
		securityModes = append(securityModes, "JLS")
	}
	if len(securityModes) > 1 {
		return nil, errors.New("security modes are mutually exclusive: " + strings.Join(securityModes, ", "))
	}
	tlsConfig := &vmess.TLSConfig{
		Host:              option.SNI,
		SkipCertVerify:    option.SkipCertVerify,
		NameCertVerify:    option.NameCertVerify,
		NextProtos:        option.ALPN,
		FingerPrint:       option.Fingerprint,
		Certificate:       option.Certificate,
		PrivateKey:        option.PrivateKey,
		ClientFingerprint: option.ClientFingerprint,
		ECH:               echConfig,
		ShadowTLS:         shadowTLSConfig,
		Restls:            restlsConfig,
		JLS:               jlsConfig,
	}
	if tlsConfig.Host == "" {
		tlsConfig.Host = option.Server
	}
	tOption.TLSConfig = tlsConfig

	client := anytls.NewClient(context.TODO(), tOption)
	outbound.client = client

	return outbound, nil
}
