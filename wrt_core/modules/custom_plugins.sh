#!/usr/bin/env bash
# 额外第三方插件：克隆到 package/custom，并准备 PassWall2 预编译二进制。

CUSTOM_PLUGIN_DIR=""

custom_plugin_dir() {
    if [[ -z "$CUSTOM_PLUGIN_DIR" ]]; then
        CUSTOM_PLUGIN_DIR="$BUILD_DIR/package/custom"
    fi
    printf '%s\n' "$CUSTOM_PLUGIN_DIR"
}

clone_plugin_repo() {
    local repo_url="$1"
    local repo_branch="$2"
    local dest="$3"
    local tmp_dir

    tmp_dir=$(mktemp -d) || return 1
    echo "正在克隆插件仓库：$repo_url@$repo_branch"
    if ! git_retry clone --depth 1 -b "$repo_branch" "$repo_url" "$tmp_dir"; then
        echo "错误：克隆插件仓库失败：$repo_url@$repo_branch" >&2
        rm -rf "$tmp_dir"
        return 1
    fi
    rm -rf "$dest"
    mkdir -p "$(dirname "$dest")"
    mv "$tmp_dir" "$dest"
    rm -rf "$dest/.git"
}

copy_plugin_subdirs() {
    local repo_url="$1"
    local repo_branch="$2"
    local tmp_dir
    local target_root
    local subdir
    local package_name
    shift 2
    local subdirs=("$@")

    target_root=$(custom_plugin_dir)
    tmp_dir=$(mktemp -d) || return 1
    echo "正在克隆插件仓库：$repo_url@$repo_branch"
    if ! git_retry clone --depth 1 -b "$repo_branch" "$repo_url" "$tmp_dir"; then
        echo "错误：克隆插件仓库失败：$repo_url@$repo_branch" >&2
        rm -rf "$tmp_dir"
        return 1
    fi
    for subdir in "${subdirs[@]}"; do
        if [ ! -d "$tmp_dir/$subdir" ]; then
            echo "错误：插件仓库 $repo_url 缺少目录：$subdir" >&2
            rm -rf "$tmp_dir"
            return 1
        fi
        package_name=$(basename "$subdir")
        rm -rf "$target_root/$package_name"
        mkdir -p "$target_root"
        cp -a "$tmp_dir/$subdir" "$target_root/$package_name"
        rm -rf "$target_root/$package_name/.git"
    done
    rm -rf "$tmp_dir"
}

prepare_passwall2_plugin() {
    local plugin_dir
    local makefile
    local xray_ver="v26.12.22"
    local geoview_ver="0.2.9"
    local xray_url="https://github.com/XTLS/Xray-core/releases/download/${xray_ver}/Xray-linux-arm64-v8a.zip"
    local geoview_url="https://github.com/snowie2000/geoview/releases/download/${geoview_ver}/geoview-linux-arm64"
    local tmp_dir
    local expected
    local actual

    plugin_dir="$(custom_plugin_dir)/luci-app-passwall2"
    makefile="$plugin_dir/Makefile"
    if [ ! -f "$makefile" ]; then
        echo "错误：未找到 luci-app-passwall2 Makefile：$makefile" >&2
        return 1
    fi

    # 核心/数据改为预编译二进制，不再依赖源码包。
    sed -i \
        -e 's/+geoview//g' \
        -e 's/+v2ray-geoip//g' \
        -e 's/+v2ray-geosite//g' \
        -e 's/+xray-core//g' \
        -e 's/+sing-box//g' \
        "$makefile"

    python3 - "$makefile" <<'PY'
import re
import sys

path = sys.argv[1]
with open(path) as fh:
    text = fh.read()

new = re.sub(
    r"(?ms)^define Package/\$\(PKG_NAME\)/config\n.*?^endef\n",
    "",
    text,
    count=1,
)
if new == text:
    print("::warning::luci-app-passwall2 config block not found; leaving Makefile unchanged")
else:
    with open(path, "w") as fh:
        fh.write(new)
    print("removed luci-app-passwall2 core config block")
PY

    tmp_dir=$(mktemp -d) || return 1
    mkdir -p "$BUILD_DIR/files/usr/bin" "$BUILD_DIR/files/usr/share/v2ray"

    echo "下载 Xray ${xray_ver} ..."
    if ! curl_retry -fsSL --connect-timeout 20 -o "$tmp_dir/xray.zip" "$xray_url" ||
        ! curl_retry -fsSL --connect-timeout 20 -o "$tmp_dir/xray.dgst" "${xray_url}.dgst"; then
        echo "错误：下载 Xray 失败" >&2
        rm -rf "$tmp_dir"
        return 1
    fi

    expected=$(sed -n 's/^SHA2-256= *//p' "$tmp_dir/xray.dgst" | head -n1)
    actual=$(sha256sum "$tmp_dir/xray.zip" | awk '{print $1}')
    if [ -z "$expected" ] || [ "$actual" != "$expected" ]; then
        echo "错误：Xray SHA256 校验失败：${actual} != ${expected}" >&2
        rm -rf "$tmp_dir"
        return 1
    fi

    python3 - "$tmp_dir/xray.zip" "$tmp_dir/xray" <<'PY'
import sys
import zipfile

archive, target = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(archive) as zf:
    for name in ("xray", "geoip.dat", "geosite.dat"):
        zf.extract(name, target)
PY

    install -m 0755 "$tmp_dir/xray/xray" "$BUILD_DIR/files/usr/bin/xray"
    install -m 0644 "$tmp_dir/xray/geoip.dat" "$BUILD_DIR/files/usr/share/v2ray/geoip.dat"
    install -m 0644 "$tmp_dir/xray/geosite.dat" "$BUILD_DIR/files/usr/share/v2ray/geosite.dat"

    echo "下载 Geoview ${geoview_ver} ..."
    if ! curl_retry -fsSL --connect-timeout 20 -o "$BUILD_DIR/files/usr/bin/geoview" "$geoview_url"; then
        echo "错误：下载 Geoview 失败" >&2
        rm -rf "$tmp_dir"
        return 1
    fi
    chmod 0755 "$BUILD_DIR/files/usr/bin/geoview"

    rm -rf "$tmp_dir"
    echo "PassWall2 预编译 Xray/Geoview 已准备完成"
}

install_custom_plugins() {
    local plugin_root
    local package_name

    plugin_root=$(custom_plugin_dir)
    mkdir -p "$plugin_root"

    # XxStyle 主题四件套
    copy_plugin_subdirs "https://github.com/xxosdev/luci-theme-xxstyle.git" "main" \
        packages/luci-theme-xxstyle packages/luci-app-xxstyle packages/xxstyle-data packages/xxstyle-stun || return 1

    # Lumen 纯 C 边缘网关
    clone_plugin_repo "https://github.com/xxosdev/luci-app-lumen.git" "main" \
        "$plugin_root/luci-app-lumen" || return 1

    # ddns-go 核心 + LuCI
    copy_plugin_subdirs "https://github.com/xxosdev/luci-app-ddns-go.git" "main" \
        ddns-go luci-app-ddns-go || return 1

    # ZMesh
    copy_plugin_subdirs "https://github.com/xxosdev/zmesh.git" "main" \
        zmesh luci-app-zmesh || return 1
    copy_plugin_subdirs "https://github.com/xxosdev/zmesh-agent.git" "main" \
        zmesh-agent || return 1

    # PassWall2 壳子 + 预编译 Xray/Geoview
    copy_plugin_subdirs "https://github.com/Openwrt-Passwall/openwrt-passwall2.git" "main" \
        luci-app-passwall2 || return 1
    prepare_passwall2_plugin || return 1

    for package_name in luci-theme-xxstyle luci-app-xxstyle xxstyle-data xxstyle-stun \
        luci-app-lumen ddns-go luci-app-ddns-go zmesh luci-app-zmesh zmesh-agent luci-app-passwall2; do
        if [ ! -f "$plugin_root/$package_name/Makefile" ]; then
            echo "错误：自定义插件缺少 Makefile：$plugin_root/$package_name" >&2
            return 1
        fi
    done

    echo "自定义插件准备完成：$plugin_root"
}
