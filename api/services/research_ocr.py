"""Bounded local OCR for the image pages of selected Xiaohongshu and Douyin posts."""

import asyncio
import base64
import hashlib
import io
import json
import os
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path
from urllib.parse import urljoin, urlsplit

import httpx

from base.runtime_paths import application_root, library_data_root, resource_path
from .public_network import public_target
from .worker_process import terminate_worker, windows_process_job, worker_environment

MAX_IMAGES = 60
MAX_IMAGE_BYTES = 8 * 1024 * 1024
MAX_IMAGE_TEXT = 24000
MAX_THUMBNAIL_BYTES = 300_000
OCR_SECONDS = 90
CACHE_SECONDS = 30 * 86400
REASONS = {
    'engine': 'Windows 本地 OCR 不可用，需要 Windows 10/11',
    'language': '未安装中文 OCR，请在 Windows 语言设置中安装中文的光学字符识别组件',
    'decode': '图片格式无法解码或图片已损坏',
    'too_large': '图片超过本地 OCR 的像素上限',
    'text_limit': '单张图片文字超过 24000 字上限，请在原图中复核',
    'recognition': '本地 OCR 识别失败，可重试',
    'download': '图片下载失败、超过 8 MB 或平台限制公开访问',
    'timeout': '图片文字识别超时，已取得的内容保留，可重试',
}


def ocr_environment():
    env = worker_environment()
    env.update({key: value for key, value in os.environ.items() if key.upper() in {
        'SYSTEMDRIVE', 'HOMEDRIVE', 'HOMEPATH', 'PROGRAMDATA', 'ALLUSERSPROFILE', 'PROGRAMFILES', 'PROGRAMFILES(X86)'}})
    return env


@contextmanager
def system_dll_search():
    """System PowerShell must not inherit PyInstaller's private DLL directory."""
    if os.name != 'nt' or not getattr(sys, 'frozen', False):
        yield
        return
    import ctypes
    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    previous = ctypes.create_unicode_buffer(32768)
    kernel.GetDllDirectoryW(len(previous), previous)
    kernel.SetDllDirectoryW(None)
    try:
        yield
    finally:
        kernel.SetDllDirectoryW(previous.value or None)


def component(state='missing', reason=''):
    return {'state': state, 'text': '', 'entries': [], 'reason': reason, 'truncated': False}


async def download_image(url, target):
    from .reading_media import REFERERS, media_url
    referer = REFERERS["douyin" if media_url("douyin", url) else "xhs"]
    async with httpx.AsyncClient(timeout=15, trust_env=False, follow_redirects=False) as client:
        async with asyncio.timeout(20):
            for _ in range(6):
                pinned, host = await public_target(url)
                async with client.stream('GET', pinned, headers={'Host': urlsplit(url).netloc,
                        'User-Agent': 'Mozilla/5.0', 'Referer': referer},
                        extensions={'sni_hostname': host}) as response:
                    if response.status_code in {301, 302, 303, 307, 308}:
                        location = response.headers.get('location')
                        if not location:
                            raise ValueError('missing redirect')
                        url = urljoin(url, location)
                        continue
                    response.raise_for_status()
                    if int(response.headers.get('content-length', '0')) > MAX_IMAGE_BYTES:
                        raise ValueError('image size')
                    size = 0
                    with target.open('wb') as output:
                        async for chunk in response.aiter_bytes(65536):
                            size += len(chunk)
                            if size > MAX_IMAGE_BYTES:
                                raise ValueError('image size')
                            output.write(chunk)
                    if not size:
                        raise ValueError('empty image')
                    return
    raise ValueError('too many redirects')


async def run_native_ocr(path=None, probe=False):
    if os.name != 'nt':
        return {'state': 'failed', 'code': 'engine'}
    executable = Path(os.environ.get('SystemRoot', r'C:\Windows')) / 'System32/WindowsPowerShell/v1.0/powershell.exe'
    command = [str(executable), '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
               '-File', str(resource_path('scripts', 'research_ocr_worker.ps1'))]
    if probe:
        command.append('-Probe')
    proc, handle = None, None
    try:
        env = ocr_environment()
        if getattr(sys, 'frozen', False):
            bundle = str(resource_path()).casefold().rstrip('\\/')
            env['PATH'] = os.pathsep.join(entry for entry in env.get('PATH', '').split(os.pathsep)
                if entry.casefold().rstrip('\\/') != bundle and not entry.casefold().startswith(bundle + os.sep))
        with system_dll_search():
            proc = await asyncio.create_subprocess_exec(*command, env=env,
                stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
                creationflags=subprocess.CREATE_NO_WINDOW)
        handle = windows_process_job(proc)
        async with asyncio.timeout(20):
            output, _ = await proc.communicate((json.dumps({'path': str(Path(path).resolve())} if path else {}) + '\n').encode('utf-8'))
        if len(output) > 256000:
            raise ValueError('worker size')
        result = json.loads(output.decode('utf-8-sig'))
        if not isinstance(result, dict) or result.get('state') not in {'ok', 'failed'}:
            raise ValueError('worker result')
        if result['state'] == 'ok' and (proc.returncode or not isinstance(result.get('text', ''), str) or len(result.get('text', '')) > MAX_IMAGE_TEXT):
            raise ValueError('worker text')
        return result
    except TimeoutError:
        return {'state': 'failed', 'code': 'timeout'}
    except (OSError, ValueError):
        return {'state': 'failed', 'code': 'engine'}
    finally:
        if handle is not None:
            handle.Close()
        await terminate_worker(proc)


async def recognize_image(path, mode='ocr'):
    """Decode existing Pillow formats in the isolated worker, then call Windows OCR."""
    from PIL import Image, ImageOps
    converted = Path(path).with_name(Path(path).name + '.ocr.png')
    try:
        with Image.open(path) as image:
            width, height = image.size
            if width * height > 40000000 or width > 40000 or height > 40000:
                return {'state': 'failed', 'code': 'too_large'}
            image = ImageOps.exif_transpose(image)
            if image.width > 10000:
                return {'state': 'failed', 'code': 'too_large'}
            if image.mode in {'RGBA', 'LA'} or 'transparency' in image.info:
                rgba = image.convert('RGBA')
                background = Image.new('RGB', rgba.size, 'white')
                background.paste(rgba, mask=rgba.getchannel('A'))
                image = background
            else:
                image = image.convert('RGB')
            image.info.clear()
            if mode != 'thumbnail':
                image.save(converted)
            thumbnail = None
            if mode in {'thumbnail', 'ocr_thumbnail'}:
                image.thumbnail((1024, 1024))
                buffer = io.BytesIO()
                image.save(buffer, format='JPEG', quality=78)
                if buffer.tell() <= MAX_THUMBNAIL_BYTES:
                    thumbnail = base64.b64encode(buffer.getvalue()).decode('ascii')
    except Exception:
        return {'state': 'failed', 'code': 'decode'}
    result = await run_native_ocr(converted) if mode != 'thumbnail' else {'state': 'failed', 'code': 'engine'}
    if thumbnail:
        result['thumbnail'] = thumbnail
    return result


async def run_ocr(path=None, probe=False, *, mode='ocr'):
    if probe or (os.name != 'nt' and mode == 'ocr'):
        return await run_native_ocr(probe=True)
    command = ([sys.executable, '--ocr-worker'] if getattr(sys, 'frozen', False) else
               [sys.executable, '-m', 'api.services.research_ocr'])
    proc, handle = None, None
    try:
        proc = await asyncio.create_subprocess_exec(*command, cwd=application_root(), env=ocr_environment(),
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
            creationflags=subprocess.CREATE_NO_WINDOW if os.name == 'nt' else 0)
        handle = windows_process_job(proc)
        async with asyncio.timeout(25):
            output, _ = await proc.communicate((json.dumps({'mode': mode, 'path': str(Path(path).resolve())}) + '\n').encode())
        if len(output) > 256000 + MAX_THUMBNAIL_BYTES * 4 // 3:
            raise ValueError('worker size')
        event = json.loads(output)
        if proc.returncode or event.get('type') != 'done' or not isinstance(event.get('result'), dict):
            raise ValueError('worker result')
        return event['result']
    except TimeoutError:
        return {'state': 'failed', 'code': 'timeout'}
    except (OSError, ValueError):
        return {'state': 'failed', 'code': 'engine'}
    finally:
        if handle is not None:
            handle.Close()
        await terminate_worker(proc)


class OcrService:
    def __init__(self, root=None, temporary_root=None, max_images=MAX_IMAGES, concurrency=1):
        self.root = Path(root) if root is not None else library_data_root() / 'research-ocr'
        self.temporary_root = Path(temporary_root) if temporary_root else self.root
        self.max_images = max(1, min(int(max_images or MAX_IMAGES), MAX_IMAGES))
        self.concurrency = max(1, min(concurrency, 2))
        self.thumbnails = None
        self.status = None

    def cached(self, identity):
        path = self.root / (identity + '.json')
        try:
            if time.time() - path.stat().st_mtime > CACHE_SECONDS or path.stat().st_size > 128000:
                return None
            value = json.loads(path.read_text(encoding='utf-8'))
            if value.get('version') != 1 or not isinstance(value.get('text'), str) or len(value['text']) > MAX_IMAGE_TEXT:
                return None
            return {'text': value['text'], 'language': str(value.get('language') or '')[:24]}
        except (OSError, ValueError, TypeError, AttributeError):
            return None

    def save(self, identity, value):
        try:
            self.root.mkdir(parents=True, exist_ok=True)
            path = self.root / (identity + '.json')
            temporary = path.with_suffix('.tmp')
            temporary.write_text(json.dumps({'version': 1, 'text': value['text'], 'language': value.get('language', '')}, ensure_ascii=False), encoding='utf-8')
            temporary.replace(path)
            used = 0
            for index, old in enumerate(sorted(self.root.glob('*.json'), key=lambda row: row.stat().st_mtime, reverse=True)):
                used += old.stat().st_size
                if index >= 512 or used > 32 * 1024 * 1024 or time.time() - old.stat().st_mtime > CACHE_SECONDS:
                    old.unlink(missing_ok=True)
        except OSError:
            pass

    async def collect(self, source, detail, previous=None, publish=lambda value, message: None):
        from .reading_platforms import first_url
        platform = source['platform']
        if platform not in {'xhs', 'douyin'}:
            return component('not_applicable')
        detail = detail if isinstance(detail, dict) else {}
        actual = detail.get('aweme_id') if platform == 'douyin' else detail.get('note_id') or detail.get('id')
        if str(actual or '') != str(source['content_id']):
            value = previous or component()
            return {**value, 'state': 'failed', 'reason': '未取得对应原帖的配图，已有图片文字保留', 'truncated': bool(value['entries'])}
        if platform == 'xhs' and detail.get('type') == 'video':
            return component('not_applicable')
        images = detail.get('image_list') if platform == 'xhs' else (
            detail.get('images') or (detail.get('image_post_info') or {}).get('images'))
        if not isinstance(images, list) or not images:
            return component('missing', '原帖未返回配图，不能判断图片是否有文字')
        rows, cached_count = [], 0
        retained = {row.get('id'): row for row in (previous or {}).get('entries', []) if row.get('state') in {'ok', 'empty'}}

        def snapshot(reason=''):
            failed = sum(row['state'] == 'failed' for row in rows)
            empty = sum(row['state'] == 'empty' for row in rows)
            remaining = len(images) - len(rows)
            return {**component('failed' if failed or remaining else 'ok', reason), 'entries': sorted(rows, key=lambda row: row['image']),
                'truncated': bool(failed or remaining), 'metadata': {'engine': 'windows-ocr', 'total': len(images),
                    'processed': len(rows), 'recognized': len(rows) - failed - empty, 'empty': empty, 'failed': failed,
                    'cached_images': cached_count, 'failures': [
                        {'image': row['image'], 'reason': row.get('reason', REASONS['recognition'])} for row in rows if row['state'] == 'failed']}}

        cap = min(MAX_IMAGES, self.max_images)
        pending = []
        for index, image in enumerate(images[:cap], 1):
            url = first_url(platform, image)
            # Keep the original XHS cache key so upgrades do not repeat OCR.
            key = source['content_id'] if platform == 'xhs' else f"douyin:{source['content_id']}"
            identity = hashlib.sha256(json.dumps([1, key, image.get('file_id') if isinstance(image, dict) else '',
                urlsplit(url)._replace(query='', fragment='').geturl() if url else '', index]).encode()).hexdigest()
            saved = retained.get(identity) or self.cached(identity)
            row = {'id': identity, 'image': index, 'text': '', 'state': 'failed'}
            preview = self.thumbnails is not None and index <= 2
            if saved is not None:
                row.update(text=saved['text'], state='ok' if saved['text'].strip() else 'empty')
                cached_count += 1
                rows.append(row)
            if url and (saved is None or preview):
                pending.append((row, url, preview))
            elif saved is None:
                rows.append({**row, 'reason': '原帖未返回可读取的图片地址'})

        async def recognize(row, url, preview):
            with tempfile.TemporaryDirectory(prefix='ocr-', dir=self.temporary_root) as temp:
                path = Path(temp) / 'image.bin'
                publish(snapshot(), f"正在识别原帖第 {row['image']}/{len(images)} 张图片文字")
                try:
                    await download_image(url, path)
                except Exception:
                    result = {'state': 'failed', 'code': 'download'}
                else:
                    if preview:
                        mode = 'thumbnail' if row['state'] != 'failed' or self.status['state'] != 'ok' else 'ocr_thumbnail'
                        result = await run_ocr(path, mode=mode)
                        if result.get('thumbnail'):
                            self.thumbnails[row['image']] = result.pop('thumbnail')
                    else:
                        result = await run_ocr(path)
            if row['state'] != 'failed':
                return
            if result['state'] == 'ok':
                row.update(text=result['text'], state='ok' if result['text'].strip() else 'empty')
                self.save(row['id'], result)
            else:
                row['reason'] = REASONS.get(result.get('code'), REASONS['recognition'])
            rows.append(row)
            publish(snapshot(), f'已处理 {len(rows)}/{len(images)} 张图片文字')

        async def read_pending():
            while pending:
                await recognize(*pending.pop(0))

        try:
            async with asyncio.timeout(OCR_SECONDS):
                if rows:
                    publish(snapshot(), f'已处理 {len(rows)}/{len(images)} 张图片文字')
                if pending:
                    if self.status is None and any(row['state'] == 'failed' for row, _, _ in pending):
                        self.status = await run_ocr(probe=True)
                    if self.status and self.status['state'] != 'ok':
                        reason = REASONS.get(self.status.get('code'), REASONS['engine'])
                        if self.thumbnails is None:
                            rows.append({**pending[0][0], 'reason': reason})
                            publish(snapshot(reason), '本地图片文字识别不可用')
                            return snapshot(reason)
                        pending = [item for item in pending if item[2]]
                    self.temporary_root.mkdir(parents=True, exist_ok=True)
                    workers = [asyncio.create_task(read_pending()) for _ in range(min(self.concurrency, len(pending)))]
                    try:
                        await asyncio.gather(*workers)
                    finally:
                        for task in workers:
                            if not task.done():
                                task.cancel()
                        await asyncio.gather(*workers, return_exceptions=True)
        except TimeoutError:
            return snapshot(REASONS['timeout'])
        reason = f'已处理 {len(rows)}/{len(images)} 张图片'
        if len(images) > cap:
            reason += f'；最多识别前 {cap} 张'
        if any(row['state'] == 'failed' for row in rows):
            reason += '；部分图片失败，可重试，已有文字保留'
        elif not any(row['text'].strip() for row in rows):
            reason += '；未识别到文字，不代表图片没有信息'
        return snapshot(reason)


def ocr_worker_main():
    """Isolated single-image OCR worker entrypoint (--ocr-worker / -m api.services.research_ocr)."""
    import logging
    logging.disable(logging.CRITICAL)

    def emit(event):
        sys.stdout.buffer.write((json.dumps(event, ensure_ascii=False, allow_nan=False) + "\n").encode("utf-8"))
        sys.stdout.buffer.flush()

    try:
        payload = json.loads(sys.stdin.buffer.readline(1024 * 1024))
        if payload.get("mode") not in {"ocr", "ocr_thumbnail", "thumbnail"} or not isinstance(payload.get("path"), str):
            raise ValueError("invalid ocr payload")
        result = asyncio.run(recognize_image(payload["path"], payload["mode"]))
        emit({"type": "done", "result": result})
        return 0
    except Exception:
        emit({"type": "done", "result": {"state": "failed", "code": "engine"}})
        return 1


if __name__ == "__main__":
    raise SystemExit(ocr_worker_main())
