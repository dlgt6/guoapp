import argparse
import os
import platform
import shutil
import subprocess
import sys
import time
from pathlib import Path

from app_build import app

root = Path(__file__).resolve().parents[1]

# Maven Central 偶发 429/502 限流，Flutter 自带重试仅等 100ms，无法恢复。
# 对 Gradle 下载类瞬时错误做退避重试，最多 3 次（等待 15s、30s）。
_NETWORK_MARKERS = (
    '429', '502', '503', 'too many requests', 'could not resolve',
    'could not get resource', 'could not get', 'timed out',
    'connection reset', 'transfer failed',
)


# Gradle init 脚本：为所有构建（含 Flutter SDK 的 included build :gradle）预置镜像仓库。
# 429 发生在 included build 的 buildscript 解析 kotlin-gradle-plugins-bom 时，
# 它用的是 Flutter SDK 自己的插件仓库，app 的 settings.gradle.kts / gradle.properties 都触及不到；
# init 脚本在初始化阶段对根构建和每个 included build 都生效，镜像排在官方仓库之前。
_GRADLE_MIRROR_INIT = """// 由 scripts/build_android.py 生成，用于规避 GitHub Actions 共享 IP 上的 Maven Central 429。
def mirrorRepos = [
    'https://maven.aliyun.com/repository/gradle-plugin',
    'https://maven.aliyun.com/repository/public',
    'https://maven.aliyun.com/repository/google',
]

gradle.beforeSettings { settings ->
    try {
        settings.pluginManagement.repositories {
            mirrorRepos.each { u -> maven { url = u } }
        }
    } catch (Throwable ignored) {}
}

gradle.settingsEvaluated { settings ->
    try {
        settings.pluginManagement.repositories {
            mirrorRepos.each { u -> maven { url = u } }
        }
    } catch (Throwable ignored) {}
    try {
        settings.dependencyResolutionManagement.repositories {
            mirrorRepos.each { u -> maven { url = u } }
        }
    } catch (Throwable ignored) {}
}

gradle.allprojects { project ->
    try {
        project.buildscript.repositories {
            mirrorRepos.each { u -> maven { url = u } }
        }
    } catch (Throwable ignored) {}
    try {
        project.repositories {
            mirrorRepos.each { u -> maven { url = u } }
        }
    } catch (Throwable ignored) {}
}
"""


def prepare_gradle_mirrors(environment):
    """把镜像 init 脚本写入 Gradle User Home，使其对根构建与 included build 生效。"""
    gradle_home = Path(environment.get('GRADLE_USER_HOME', Path.home() / '.gradle'))
    init_dir = gradle_home / 'init.d'
    init_dir.mkdir(parents=True, exist_ok=True)
    init_file = init_dir / 'guoapp-mirrors.init.gradle'
    init_file.write_text(_GRADLE_MIRROR_INIT, encoding='utf-8')
    print(f'已写入 Gradle 镜像 init 脚本：{init_file}', flush=True)


def run_flutter_build(arguments, environment):
    """执行 flutter build，遇到依赖下载的瞬时网络错误时退避重试。"""
    for attempt in range(3):
        process = subprocess.Popen(
            arguments,
            cwd=root,
            env=environment,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors='replace',
        )
        lines = []
        for line in process.stdout:
            sys.stdout.write(line)
            lines.append(line)
        sys.stdout.flush()
        returncode = process.wait()
        if returncode == 0:
            return
        output = ''.join(lines)
        transient = any(marker in output.lower() for marker in _NETWORK_MARKERS)
        if attempt == 2 or not transient:
            raise SystemExit(returncode)
        wait = 15 * (attempt + 1)
        print(
            f'Gradle 依赖下载疑似限流/网络错误，{wait} 秒后重试（第 {attempt + 2} 次）。',
            flush=True,
        )
        time.sleep(wait)


parser = argparse.ArgumentParser()
parser.add_argument('--abi', action='append', choices=['arm64-v8a', 'armeabi-v7a', 'x86_64'])
options = parser.parse_args()
env = os.environ.copy()
if platform.system() == 'Darwin':
    env['LANG'] = 'en_US.UTF-8'
    env['LC_ALL'] = 'en_US.UTF-8'
env.setdefault('GOPROXY', 'https://goproxy.cn,direct')
env.setdefault('GOSUMDB', 'off')
flutter = shutil.which('flutter')
if not flutter:
    raise SystemExit('请先将 Flutter SDK 的 bin 目录加入 PATH。')
prepare_gradle_mirrors(env)
abi_args = [item for abi in options.abi or [] for item in ['--abi', abi]]
subprocess.run([sys.executable, str(root / 'scripts' / 'build_native.py'), '--platform', 'android', *abi_args],
               cwd=root, env=env, check=True)
subprocess.run([flutter, 'pub', 'get'], cwd=root, env=env, check=True)
build_args = [flutter, 'build', 'apk', '--release', '--split-per-abi', '--no-pub', *app.flutter_arguments]
if options.abi:
    targets = {'arm64-v8a': 'android-arm64', 'armeabi-v7a': 'android-arm', 'x86_64': 'android-x64'}
    build_args += ['--target-platform', ','.join(targets[abi] for abi in options.abi)]
run_flutter_build(build_args, env)
subprocess.run([sys.executable, str(root / 'scripts' / 'package_release.py'), '--platform', 'android', *abi_args],
               cwd=root, env=env, check=True)
