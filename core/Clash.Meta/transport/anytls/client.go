package anytls

import (
	"context"
	"crypto/sha256"
	"encoding/binary"
	"net"
	"path/filepath"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/common/buf"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/transport/anytls/padding"
	"github.com/metacubex/mihomo/transport/anytls/session"
	"github.com/metacubex/mihomo/transport/vmess"

	M "github.com/metacubex/sing/common/metadata"
	N "github.com/metacubex/sing/common/network"
	"github.com/metacubex/sing/common/uot"
)

const paddingCacheFileName = "anytls-padding-cache.json"

type ClientConfig struct {
	Password                 string
	ClientMetadata           string
	IdleSessionCheckInterval time.Duration
	IdleSessionTimeout       time.Duration
	MinIdleSession           int
	DisableReuse             bool
	Multiplex                bool
	MultiplexMaxStreams      int
	MaxStreamsPerSession     int
	MaxStreamQueueBytes      int64
	MaxSessionBufferedBytes  int64
	MaxOutboundQueueBytes    int64
	MaxQueueItems            int
	GlobalBufferBytes        int64
	Server                   M.Socksaddr
	Dialer                   N.Dialer
	TLSConfig                *vmess.TLSConfig
}

type Client struct {
	passwordSha256 []byte
	tlsConfig      *vmess.TLSConfig
	dialer         N.Dialer
	server         M.Socksaddr
	sessionClient  *session.Client
	padding        atomic.Pointer[padding.PaddingFactory]
}

func NewClient(ctx context.Context, config ClientConfig) *Client {
	pw := sha256.Sum256([]byte(config.Password))
	c := &Client{
		passwordSha256: pw[:],
		tlsConfig:      config.TLSConfig,
		dialer:         config.Dialer,
		server:         config.Server,
	}
	// Initialize the padding state of this client. Prefer the scheme cached
	// from the previous run; the server will push a new one if it changed.
	cacheKey := padding.CacheKey(config.Server.String(), pw[:])
	cachePath := ""
	if home := constant.Path.HomeDir(); home != "" {
		cachePath = filepath.Join(home, paddingCacheFileName)
	}
	if cachePath != "" {
		if raw := padding.LoadCachedScheme(cachePath, cacheKey); len(raw) > 0 {
			padding.UpdatePaddingScheme(raw, &c.padding)
		}
	}
	if c.padding.Load() == nil {
		padding.UpdatePaddingScheme(padding.DefaultPaddingScheme, &c.padding)
	}
	limits := session.Limits{
		MaxStreamsPerSession:    config.MaxStreamsPerSession,
		MaxStreamQueueBytes:     config.MaxStreamQueueBytes,
		MaxSessionBufferedBytes: config.MaxSessionBufferedBytes,
		MaxOutboundQueueBytes:   config.MaxOutboundQueueBytes,
		MaxQueueItems:           config.MaxQueueItems,
		GlobalBufferBytes:       config.GlobalBufferBytes,
	}
	c.sessionClient = session.NewClient(ctx, c.createOutboundTLSConnection, &c.padding, config.ClientMetadata, config.IdleSessionCheckInterval, config.IdleSessionTimeout, config.MinIdleSession, config.DisableReuse, config.Multiplex, config.MultiplexMaxStreams, limits)
	if cachePath != "" {
		c.sessionClient.SetPaddingUpdateHook(func(rawScheme []byte) {
			if err := padding.SaveCachedScheme(cachePath, cacheKey, rawScheme); err != nil {
				log.Warnln("[AnyTLS] cache padding scheme failed: %v", err)
			}
		})
	}
	return c
}

func (c *Client) CreateProxy(ctx context.Context, destination M.Socksaddr) (net.Conn, error) {
	return c.createProxy(ctx, destination, true)
}

func (c *Client) createProxy(ctx context.Context, destination M.Socksaddr, enableFirstWritePadding bool) (net.Conn, error) {
	conn, err := c.sessionClient.CreateStream(ctx)
	if err != nil {
		return nil, err
	}
	err = M.SocksaddrSerializer.WriteAddrPort(conn, destination)
	if err != nil {
		conn.Close()
		return nil, err
	}
	if enableFirstWritePadding {
		if st, ok := conn.(*session.Stream); ok {
			st.EnableFirstWritePadding()
		}
	}
	return conn, nil
}

// CreatePacketConn creates a UDP-over-TCP packet connection using the AnyTLS
// UoT framing. The returned connection keeps datagram boundaries and drops
// only individual datagrams when its bounded queues are full.
func (c *Client) CreatePacketConn(ctx context.Context, destination M.Socksaddr) (net.PacketConn, error) {
	conn, err := c.createProxy(ctx, uot.RequestDestination(2), false)
	if err != nil {
		return nil, err
	}
	return newUOTPacketConn(conn, destination), nil
}

func (c *Client) createOutboundTLSConnection(ctx context.Context) (net.Conn, error) {
	conn, err := c.dialer.DialContext(ctx, N.NetworkTCP, c.server)
	if err != nil {
		return nil, err
	}

	b := buf.NewPacket()
	defer b.Release()

	b.Write(c.passwordSha256)
	var paddingLen int
	if pad := c.padding.Load().GenerateRecordPayloadSizes(0); len(pad) > 0 {
		paddingLen = pad[0]
	}
	binary.BigEndian.PutUint16(b.Extend(2), uint16(paddingLen))
	if paddingLen > 0 {
		b.WriteZeroN(paddingLen)
	}

	tlsConn, err := vmess.StreamTLSConn(ctx, conn, c.tlsConfig)
	if err != nil {
		conn.Close()
		return nil, err
	}

	_, err = b.WriteTo(tlsConn)
	if err != nil {
		tlsConn.Close()
		return nil, err
	}
	return tlsConn, nil
}

func (h *Client) Close() error {
	return h.sessionClient.Close()
}
