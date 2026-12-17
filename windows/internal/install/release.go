package install

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path"
	"strings"
	"time"
)

var officialClient = &http.Client{
	Timeout: 30 * time.Minute,
	CheckRedirect: func(req *http.Request, via []*http.Request) error {
		if len(via) > 8 || req.URL.Scheme != "https" || req.URL.User != nil {
			return errors.New("下载站点重定向无效")
		}
		return nil
	},
}

type release struct{ url, digest string }

func (r release) name() string { return path.Base(r.url) }

func request(ctx context.Context, client *http.Client, address string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil || req.URL.Scheme != "https" || req.URL.User != nil {
		return nil, errors.New("官方发行地址无效")
	}
	resp, err := client.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		// Redirects to GitHub assets can contain signed URLs.
		var u *url.Error
		if errors.As(err, &u) {
			err = u.Err
		}
		return nil, fmt.Errorf("下载 %s 失败：%w", req.URL.Hostname(), err)
	}
	if resp.StatusCode != http.StatusOK {
		resp.Body.Close()
		return nil, fmt.Errorf("下载 %s 失败，HTTP %d", req.URL.Hostname(), resp.StatusCode)
	}
	return resp, nil
}

func resolve(ctx context.Context, client *http.Client, tool, version string) (release, error) {
	var address, archive string
	digestLen := 64
	switch tool {
	case "java":
		address = "https://api.adoptium.net/v3/assets/latest/" + version + "/hotspot?architecture=x64&image_type=jdk&os=windows&vendor=eclipse"
	case "node":
		dir := "v" + version
		if !strings.Contains(version, ".") {
			dir = "latest-v" + version + ".x"
		}
		address = "https://nodejs.org/dist/" + dir + "/SHASUMS256.txt"
	case "maven":
		archive = "https://repo.maven.apache.org/maven2/org/apache/maven/apache-maven/" + version + "/apache-maven-" + version + "-bin.zip"
		address = archive + ".sha512"
		digestLen = 128
	case "gradle":
		archive = "https://downloads.gradle.org/distributions/gradle-" + version + "-bin.zip"
		address = archive + ".sha256"
	}
	ctx, cancel := context.WithTimeout(ctx, 45*time.Second)
	defer cancel()
	resp, err := request(ctx, client, address)
	if err != nil {
		return release{}, err
	}
	defer resp.Body.Close()
	const max = 2 << 20
	data, err := io.ReadAll(io.LimitReader(resp.Body, max+1))
	if err != nil {
		return release{}, err
	}
	if len(data) > max {
		return release{}, errors.New("官方版本清单超过大小限制")
	}
	digest := strings.TrimSpace(string(data))
	switch tool {
	case "java":
		var assets []struct {
			Binary struct {
				Package struct{ Link, Checksum string }
			}
		}
		if err := json.Unmarshal(data, &assets); err != nil {
			return release{}, err
		}
		prefix := "https://github.com/adoptium/temurin" + version + "-binaries/releases/download/"
		for _, asset := range assets {
			p := asset.Binary.Package
			u, err := url.Parse(p.Link)
			if err == nil && strings.HasPrefix(p.Link, prefix) && u.RawQuery == "" && u.Fragment == "" && path.Clean(u.Path) == u.Path &&
				strings.HasPrefix(path.Base(u.Path), "OpenJDK"+version+"U-jdk_x64_windows_hotspot_") && strings.HasSuffix(p.Link, ".zip") {
				archive, digest = p.Link, p.Checksum
				break
			}
		}
	case "node":
		for _, line := range strings.Split(string(data), "\n") {
			fields := strings.Fields(line)
			if len(fields) != 2 {
				continue
			}
			name, ok := strings.CutPrefix(fields[1], "node-v")
			if !ok {
				continue
			}
			full, ok := strings.CutSuffix(name, "-win-x64.zip")
			if !ok || !strings.Contains(full, ".") || Validate("node", full) != nil {
				continue
			}
			major, _, _ := strings.Cut(full, ".")
			if version == full || version == major {
				archive = "https://nodejs.org/dist/v" + full + "/" + fields[1]
				digest = fields[0]
				break
			}
		}
	}
	if archive == "" {
		return release{}, fmt.Errorf("没有找到适用于 Windows x64 的 %s %s 发行包", tool, version)
	}
	if _, err := hex.DecodeString(digest); len(digest) != digestLen || err != nil {
		return release{}, errors.New("官方安装包校验值无效")
	}
	return release{archive, digest}, nil
}
