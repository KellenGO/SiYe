// 四野 iOS 核心库 —— 小红书搜索结果提取脚本（在官方页面内执行）。
//
// 与 Android 版 OpenScope 的 `xhs-results.js` 同源思路：**只读页面自己已经
// 渲染出来的结果卡片**，不伪造签名请求、不读 cookie / localStorage / 表单。
// 之所以不用原生 HTTP：小红书搜索接口要求 `x-s` / `x-s-common` 签名，算法
// 随官方前端发版变化，移动端重算的维护成本与风控风险都高；网页内取数虽然
// 慢一点，但和用户自己刷网页一致，也不会因为签名过期整条链路失效。
//
// 输入输出都是 JSON 字符串。脚本必须自包含（不能引用外部变量），因为
// WKWebView 的 evaluateJavaScript 只能执行一段表达式。

import Foundation

public enum XHSWebScripts {
    /// 读取当前 `/search_result` 页面里已渲染的笔记卡片。
    ///
    /// 关键约束：
    /// - 只认 `__INITIAL_STATE__.search.feeds` 里出现过的笔记 ID，避免把推荐流
    ///   或广告卡片当成搜索结果；
    /// - 卡片链接必须是小红色官方域名的 `/explore/{24位ID}` 或 `/search_result/{24位ID}`；
    /// - 返回 `challenge` / `loginVisible` / `empty` 三个状态位，由 Swift 侧决定
    ///   是抛「需要验证」还是「需要登录」，而不是在 JS 里猜。
    public static let extractResults = #"""
    (() => {
      const unwrap = v => v && typeof v === 'object' ? (v._rawValue ?? v._value ?? v.value ?? v) : v;
      const visible = e => !!e && e.getBoundingClientRect().width > 0 && e.getBoundingClientRect().height > 0;
      const feeds = unwrap(unwrap(window.__INITIAL_STATE__?.search)?.feeds);
      const feedByID = new Map();
      for (const feed of Array.isArray(feeds) ? feeds : []) {
        const id = feed && (feed.id || feed.noteId || feed.note_id);
        if (id) feedByID.set(String(id).toLowerCase(), feed);
      }
      const cards = location.pathname === '/search_result'
        ? [...document.querySelectorAll('section.note-item, .note-item')].filter(visible) : [];
      const items = [];
      for (const card of cards) {
        const link = card.querySelector('a.cover[href]') || card.querySelector('a.title[href]');
        if (!link) continue;
        let url;
        try { url = new URL(link.href, location.href); } catch (_) { continue; }
        if (url.protocol !== 'https:' || !['www.xiaohongshu.com', 'xiaohongshu.com'].includes(url.hostname)) continue;
        const match = url.pathname.match(/\/(?:explore|search_result)\/([a-f0-9]{24})\/?$/i);
        if (!match) continue;
        const id = match[1].toLowerCase();
        if (feedByID.size > 0 && !feedByID.has(id)) continue;
        const feed = feedByID.get(id);
        const note = unwrap(feed?.noteCard || feed?.note_card) || {};
        const title = (card.querySelector('.title')?.innerText || card.querySelector('.title')?.textContent || '').trim();
        if (!title) continue;
        const author = (card.querySelector('.author .name, .author-wrapper .name, .name')?.innerText || '').trim();
        const metric = (card.querySelector('.like-wrapper .count, .count')?.innerText || '').trim();
        const image = card.querySelector('a.cover img, .cover img') || card.querySelector('img:not(.avatar)');
        const cover = unwrap(note.cover) || {};
        const thumbnail = [image?.getAttribute?.('data-src'), image?.getAttribute?.('data-original'),
          image?.currentSrc, image?.src, cover.urlDefault, cover.url_default, cover.url, cover.urlPre]
          .find(raw => typeof raw === 'string' && /^(?:https?:)?\/\/(?:[\w.-]+\.)?xhscdn\.com\//i.test(raw)) || '';
        const kind = note.type === 'video' || card.querySelector('.play-icon, .video-icon, [class*=video-play], video')
          ? 'video' : 'note';
        // 部分卡片只在同 ID 的搜索数据里附带临时访问参数。链接已有值时保持原样。
        if (kind === 'video' && !url.searchParams.get('xsec_token')) {
          const token = unwrap(feed?.xsecToken ?? feed?.xsec_token ?? note.xsecToken ?? note.xsec_token);
          if (typeof token === 'string' && token.length > 0 && token.length <= 2048) {
            url.searchParams.set('xsec_token', token);
          }
        }
        if (kind === 'video' && url.searchParams.get('xsec_token') && !url.searchParams.get('xsec_source')) {
          url.searchParams.set('xsec_source', 'pc_search');
        }
        items.push({ id, url: url.origin + url.pathname + url.search, title, author, metric, thumbnail, kind });
      }
      const text = document.body?.innerText || '';
      const hasMore = unwrap(window.__INITIAL_STATE__?.search?.hasMore);
      const challenge = /访问频繁|安全验证|请完成验证|滑动滑块|完成安全验证/.test(text);
      const loginVisible = [...document.querySelectorAll('input[placeholder*=手机号], input[placeholder*=手机], input[type=password]')].some(visible);
      const empty = /没有找到相关|暂无搜索结果|没有搜索到/.test(text);
      return JSON.stringify({
        items,
        hasMore: typeof hasMore === 'boolean' ? hasMore : true,
        challenge,
        loginVisible,
        empty,
        url: location.href
      });
    })()
    """#

    /// 只探测官方页面的状态和已显示播放器的位置，不读取或转发媒体地址。
    public static let videoStatus = #"""
    (() => {
      const visible = el => !!el && el.getBoundingClientRect().width > 0 && el.getBoundingClientRect().height > 0
        && !el.closest('[hidden],[aria-hidden=true]') && getComputedStyle(el).visibility !== 'hidden'
        && getComputedStyle(el).opacity !== '0';
      const shown = selector => [...document.querySelectorAll(selector)].some(visible);
      const result = (status, fields = {}) => JSON.stringify({status, ...fields});
      const body = (document.body?.innerText || '').trim();
      if (shown('[id*=captcha], [class*=captcha], [class*=verify-wrap], [class*=login-modal], input[placeholder*=手机], input[type=password]') ||
          /^(?:请完成安全验证|安全验证|笔记已删除|笔记暂不支持查看|内容不可见|仅自己可见|内容因违规无法查看)/m.test(body)) {
        return result('platform');
      }
      const id = location.pathname.match(/^\/(?:explore|search_result|discovery\/item)\/([a-f0-9]{24})\/?$/i)?.[1]?.toLowerCase();
      const current = window.__INITIAL_STATE__?.note?.currentNoteId;
      const routed = current?._rawValue ?? current?._value ?? current?.value ?? current;
      const video = [...document.querySelectorAll('video')].find(el => visible(el) &&
        !el.closest('aside, .note-item, .recommend-list, .related-notes, [data-testid=recommendations]'));
      if (!video && /你访问的页面不见了|页面不存在|找不到该页面|^404\s*(?:Not Found)?$/im.test(body)) return result('missing');
      if ((!id && /^\/(?:(?:explore|search_result)\/?)?$/.test(location.pathname)) ||
          (id && typeof routed === 'string' && routed && routed.toLowerCase() !== id)) return result('redirected');
      if (id && video) {
        const box = video.getBoundingClientRect();
        return result('player', {id, x:box.left + window.scrollX, y:box.top + window.scrollY,
                                 width:box.width, height:box.height});
      }
      return result('waiting');
    })()
    """#

    /// 读取当前 `/explore/{id}` 或 `/search_result/{id}` 页面的笔记详情。
    ///
    /// 正文优先级：`__INITIAL_STATE__.note.noteDetailMap[id].note`（完整字段）
    /// → 可见的 `#detail-title` / `#detail-desc`（DOM 兜底）。
    /// 图片只取 `xhscdn.com` 的 https 地址；视频笔记只给封面与介绍，不给播放地址。
    public static let extractNoteDetail = #"""
    (() => {
      const unwrap = value => {
        let current = value;
        for (let i = 0; i < 4 && current && typeof current === 'object'; i++) {
          const next = current._rawValue ?? current._value ?? current.value;
          if (next === undefined || next === current) break;
          current = next;
        }
        return current;
      };
      const cleanText = value => typeof value === 'string' ? value.replace(/\r\n?/g, '\n').trim() : '';
      const visible = element => {
        if (!element) return false;
        const rect = element.getBoundingClientRect();
        const style = getComputedStyle(element);
        return rect.width > 0 && rect.height > 0 && style.visibility !== 'hidden' && style.display !== 'none';
      };
      const currentId = (() => {
        if (!['www.xiaohongshu.com', 'xiaohongshu.com'].includes(location.hostname.toLowerCase())) return '';
        const match = location.pathname.match(/^\/(?:explore|search_result|discovery\/item)\/([a-f0-9]{24})\/?$/i);
        return match ? match[1].toLowerCase() : '';
      })();
      const state = unwrap(window.__INITIAL_STATE__);
      const noteState = unwrap(state?.note);
      const routedId = cleanText(unwrap(noteState?.currentNoteId)).toLowerCase();
      const routeMatches = !!currentId && (!routedId || routedId === currentId);
      const bodyText = document.body?.innerText || '';
      const challenge = /访问频繁|安全验证|请完成验证|滑动滑块|完成安全验证/.test(bodyText);
      const loginVisible = [...document.querySelectorAll('input[placeholder*=手机号], input[placeholder*=手机], input[type=password]')].some(visible) ||
        [...document.querySelectorAll('[id*=login], [class*=login-modal], [class*=login-container]')].some(el => visible(el) && !!el.querySelector('input'));
      const restricted = /笔记已删除|内容不可见|仅自己可见|笔记暂不支持查看|内容因违规无法查看/.test(bodyText);

      const storeEntry = routeMatches ? unwrap(unwrap(noteState?.noteDetailMap)?.[currentId]) : null;
      const storeNote = unwrap(storeEntry?.note) || unwrap(storeEntry?.noteInfo) || storeEntry;
      const storeId = cleanText(storeNote?.noteId || storeNote?.note_id || storeNote?.id || storeEntry?.noteId || storeEntry?.note_id).toLowerCase();
      const storeMatches = !!storeNote && storeId === currentId;
      const note = storeMatches ? storeNote : null;

      const numberCount = raw => {
        if (typeof raw === 'number') return Number.isFinite(raw) && raw >= 0 ? Math.floor(raw) : null;
        if (typeof raw !== 'string') return null;
        const match = raw.replace(/,/g, '').trim().match(/^([0-9]+(?:\.[0-9]+)?)\s*(万|亿|[kKmM])?\+?$/);
        if (!match) return null;
        const factor = ({ '万': 10000, '亿': 100000000, k: 1000, K: 1000, m: 1000000, M: 1000000 })[match[2]] || 1;
        const count = Number(match[1]) * factor;
        return Number.isFinite(count) && count >= 0 && count < Number.MAX_SAFE_INTEGER ? Math.floor(count) : null;
      };
      const timestampSeconds = raw => {
        if (raw == null || raw === '') return null;
        const value = typeof raw === 'number' ? raw : Number(String(raw).trim());
        if (!Number.isFinite(value) || value <= 0) return null;
        const seconds = value > 1e12 ? Math.floor(value / 1000) : Math.floor(value);
        return seconds > 0 ? seconds : null;
      };
      const safeImageUrl = raw => {
        if (typeof raw !== 'string' || !raw.trim()) return '';
        try {
          const url = new URL(raw.startsWith('//') ? `https:${raw}` : raw, location.href);
          const host = url.hostname.toLowerCase();
          if (url.protocol !== 'https:' || url.username || url.password || (url.port && url.port !== '443') ||
              !(host === 'xhscdn.com' || host.endsWith('.xhscdn.com'))) return '';
          url.hash = '';
          return url.href;
        } catch (_) { return ''; }
      };
      const dimensions = raw => {
        const value = Number(raw);
        return Number.isSafeInteger(value) && value > 0 && value <= 20000 ? value : null;
      };
      const storeImages = [];
      if (note && Array.isArray(unwrap(note.imageList))) {
        for (const image of unwrap(note.imageList)) {
          if (!image || typeof image !== 'object') continue;
          const info = Array.isArray(unwrap(image.infoList)) ? unwrap(image.infoList) : [];
          const preferred = ['WB_DFT', 'WB_PRV'];
          const candidates = preferred.flatMap(scene => info.filter(x => cleanText(x?.imageScene) === scene).map(x => x?.url));
          candidates.push(image.urlDefault, image.url);
          for (const source of candidates) {
            const url = safeImageUrl(source);
            if (url) {
              storeImages.push({ url, width: dimensions(image.width), height: dimensions(image.height) });
              break;
            }
          }
        }
      }
      const titleElement = document.querySelector('#detail-title');
      const descriptionElement = document.querySelector('#detail-desc') || document.querySelector('.note-content');
      let domTitle = '';
      let domDescription = '';
      let detailRoot = null;
      if (routeMatches && visible(titleElement) && visible(descriptionElement)) {
        for (let ancestor = titleElement; ancestor && ancestor !== document.body && ancestor !== document.documentElement; ancestor = ancestor.parentElement) {
          if (ancestor.contains(descriptionElement)) { detailRoot = ancestor; break; }
        }
        domTitle = cleanText(titleElement.innerText || titleElement.textContent);
        domDescription = cleanText(descriptionElement.innerText || descriptionElement.textContent);
      }
      const domImages = [];
      if (detailRoot) {
        const sliderScopes = detailRoot.matches('.note-slider, .note-detail-slider, [data-note-detail-slider]')
          ? [detailRoot]
          : detailRoot.querySelectorAll('.note-slider, .note-detail-slider, [data-note-detail-slider]');
        const slides = [...sliderScopes].flatMap(slider => [...slider.querySelectorAll('.swiper-slide img, img')]);
        for (const image of slides) {
          if (!visible(image)) continue;
          const url = safeImageUrl(image.currentSrc || image.src);
          if (!url) continue;
          domImages.push({ url, width: dimensions(image.naturalWidth || image.width), height: dimensions(image.naturalHeight || image.height) });
          if (domImages.length >= 30) break;
        }
      }
      const storeTitle = cleanText(note?.title);
      const storeDescription = cleanText(note?.desc) || cleanText(note?.description);
      const description = storeDescription || domDescription;
      const images = storeImages.length ? storeImages : domImages;
      const type = cleanText(unwrap(note?.type)).toLowerCase();
      const hasVideo = [unwrap(note?.video), unwrap(note?.videoInfo)]
        .some(info => info && typeof info === 'object' && Object.keys(info).length > 0);
      const kind = type === 'video' || (!type && hasVideo) ? 'video' : 'normal';
      const confirmedVideo = storeMatches && kind === 'video';
      const domConfirmed = !!detailRoot && (!!domTitle || !!domDescription || domImages.length > 0);
      const title = storeTitle || domTitle || (description ? description.split('\n').find(line => line.trim())?.trim() || '' : '') ||
        (storeMatches && !confirmedVideo && images.length ? '图文笔记' : '');
      const contentConfirmed = !!description || images.length > 0 || confirmedVideo;
      const complete = routeMatches && (storeMatches || domConfirmed) && contentConfirmed;
      const interact = unwrap(note?.interactInfo) || unwrap(note?.stats) || {};
      const stats = {};
      for (const [key, raw] of Object.entries({
        likes: interact.likedCount ?? interact.likeCount ?? interact.likes,
        favorites: interact.collectedCount ?? interact.collectCount ?? interact.favorites,
        comments: interact.commentCount ?? interact.comments,
        shares: interact.shareCount ?? interact.shares
      })) {
        const count = numberCount(raw);
        if (count != null) stats[key] = count;
      }
      const user = unwrap(note?.user) || unwrap(note?.userInfo) || {};
      const avatar = safeImageUrl(user.avatar || user.avatarUrl || user.imageb || user.image);
      const publishedAt = [note?.time, note?.createTime, note?.publishTime, note?.uploadTime].map(timestampSeconds).find(value => value != null) ?? null;
      const notices = [];
      if (challenge) notices.push('小红书要求完成安全验证，请在官方页面处理后返回。');
      if (loginVisible) notices.push('请在小红书官方页面登录后查看笔记。');
      if (restricted) notices.push('小红书当前限制显示这篇笔记的内容。');
      if (kind === 'video') notices.push('这是视频笔记，当前仅提供封面与介绍；请通过小红书官方页面观看。');
      const limited = challenge || loginVisible || restricted || !complete;
      return JSON.stringify({
        id: currentId, title, description,
        author: cleanText(user.nickname || user.nickName || user.name), avatar,
        publishedAt, stats, images, kind, challenge, loginVisible, complete, limited,
        notice: notices.length ? notices.join(' ') : null
      });
    })()
    """#

    /// 读取探索页搜索框下发的热词（小红书没有全站热榜，只有个性化「搜索发现」）。
    /// 只在用户主动进入热搜卡片时调用；读不到就整列不显示。
    public static let extractTrending = #"""
    (() => {
      const search = window.__INITIAL_STATE__?.search || {};
      const unwrap = value => value?._rawValue ?? value?.value ?? value;
      const lists = [window.__siyeTrendingResponse?.data, search.queryTrendingInfo,
        search.queryTrending, search.trending, search.hotList]
        .map(unwrap)
        .flatMap(value => Array.isArray(value) ? [value] : [value?.items, value?.list, value?.trendings,
          value?.queries, value?.queryTrendingList, value?.query_trending_list,
          value?.data?.items, value?.data?.list,
          ...Object.values(value || {}).filter(Array.isArray)].filter(Array.isArray));
      const words = (lists.find(value => value?.length) || [])
        .map(item => item?.name || item?.word || item?.keyword || item?.query || item?.search_word || item?.title || '')
        .map(word => String(word).trim())
        .filter(Boolean)
        .slice(0, 20);
      const body = document.body?.innerText || '';
      return JSON.stringify({ words, challenge: /完成验证|拖动滑块|访问过于频繁/.test(body) });
    })()
    """#
}

public enum DouyinWebScripts {
    /// 读取抖音 `/search/{keyword}?type=video` 页面已渲染的搜索结果。
    ///
    /// 抖音网页版结果卡片结构不稳定（data-e2e 时有变化），所以同时尝试
    /// 新版 DOM 结构与旧版 data-e2e 兜底；只要 URL 是 `/video/{数字ID}` 且
    /// 标题非空就接受。风控与登录状态分开上报。
    public static let extractResults = #"""
    (() => {
      const visible = el => !!el && el.getBoundingClientRect().width > 0 && el.getBoundingClientRect().height > 0;
      const body = document.body?.innerText || '';
      const challenge = [...document.querySelectorAll('[id*=captcha],[class*=captcha],[id*=verify],[class*=verify]')].some(visible)
        || /完成下列验证|拖动滑块|验证后继续|访问过于频繁|请完成安全验证/.test(body);
      const loginVisible = /登录后即可搜索|登录后搜索/.test(body)
        || [...document.querySelectorAll('input[type=password],input[placeholder*=手机号]')].some(visible);
      const items = [];
      const seen = new Set();
      if (!location.pathname.startsWith('/search/')) return JSON.stringify({ items, challenge, loginVisible });
      const anchors = document.querySelectorAll(
        '.search-result-card a[href*="/video/"], [data-e2e=search-result] a[href*="/video/"], [data-e2e=search-video] a[href*="/video/"], ' +
        '.search-result-card a[href*="/note/"], [data-e2e=search-result] a[href*="/note/"], [data-e2e=search-video] a[href*="/note/"]'
      );
      anchors.forEach(a => {
        if (!visible(a)) return;
        const card = a.closest('.search-result-card, [data-e2e=search-result], [data-e2e=search-video], li');
        if (!card) return;
        let url;
        try { url = new URL(a.href, location.href); } catch (_) { return; }
        if (url.protocol !== 'https:' || url.hostname !== 'www.douyin.com' || !/^\/(?:video|note)\/\d{8,24}\/?$/.test(url.pathname)) return;
        const id = url.pathname.split('/').filter(Boolean).pop();
        if (!id || seen.has(id)) return;
        const title = (a.querySelector(':scope > div > div:nth-child(2) > div > div:first-child')?.textContent
          || card.querySelector('[data-e2e=video-desc]')?.textContent
          || a.getAttribute('title') || '').trim();
        if (!title) return;
        const author = (a.querySelector(':scope > div > div:nth-child(2) > div > div:nth-child(2) > span:first-child > span:nth-child(2)')?.textContent
          || card.querySelector('[data-e2e=video-author]')?.textContent || '').trim();
        const metric = (a.querySelector(':scope > div > div:first-child > div:first-child > div:nth-child(2) > div:nth-child(2) > div:nth-child(3) > span:nth-child(2)')?.textContent
          || card.querySelector('[data-e2e=video-like]')?.textContent || '').trim();
        const image = a.querySelector('img:not([class*=avatar])') || card.querySelector('img:not([class*=avatar])');
        const poster = card.querySelector('video')?.poster;
        const css = card.querySelector('[style*="background-image"]')?.style?.backgroundImage || '';
        const background = css.match(/^url\(["']?(.*?)["']?\)$/)?.[1];
        const thumbnail = [poster, image?.getAttribute?.('data-src'), image?.getAttribute?.('data-original'),
          image?.currentSrc, image?.src, background]
          .find(raw => typeof raw === 'string' && /^(?:https?:)?\/\/(?:[\w.-]+\.)?(?:douyinpic|douyinvod|douyinstatic|byteimg|douyin)\.com\//i.test(raw)) || '';
        const kind = url.pathname.startsWith('/note/') ? 'note' : 'video';
        seen.add(id);
        items.push({ id, title, author, metric, thumbnail, kind, url: url.origin + url.pathname });
      });
      return JSON.stringify({
        items, challenge, loginVisible, url: location.href,
        empty: /暂无搜索结果|没有找到相关/.test(body),
        hasMore: !/没有更多了|暂时没有更多/.test(body)
      });
    })()
    """#

    /// 读取抖音视频页的详情。先看页面命名的状态对象，再扫 `script` 里的
    /// JSON（`RENDER_DATA` 是 URL 编码的）。**只认当前路由的视频 ID**，
    /// 推荐流里的其它视频一律不算 —— 否则会读到别人的标题和统计。
    public static let extractVideoDetail = #"""
    (() => {
      const match = location.pathname.match(/^\/(?:video|note)\/(\d{8,24})\/?$/);
      if (location.protocol !== 'https:' || !['www.douyin.com', 'douyin.com'].includes(location.hostname) || !match) {
        return JSON.stringify({ id: null, complete: false, notice: '当前页面不是抖音视频详情页' });
      }
      const identity = match[1];
      const body = document.body?.innerText || '';
      const challenge = [...document.querySelectorAll('[id*=captcha],[class*=captcha],[id*=verify],[class*=verify]')].some(e => {
        if (!e) return false;
        const r = e.getBoundingClientRect();
        return r.width > 0 && r.height > 0;
      }) || /完成下列验证|拖动滑块|验证后继续|访问过于频繁|请完成安全验证/.test(body);
      const loginVisible = /登录后即可查看|登录后查看/.test(body)
        || [...document.querySelectorAll('input[type=password],input[placeholder*=手机号]')].some(e => e.getBoundingClientRect().width > 0);
      const address = raw => {
        if (!raw || typeof raw !== 'object') return { url_list: [] };
        const urls = raw.url_list || raw.urlList || [];
        return { url_list: Array.isArray(urls) ? urls.filter(v => typeof v === 'string' && v.length <= 4096).slice(0, 8) : [] };
      };
      const normalize = row => {
        if (!row || typeof row !== 'object') return null;
        const id = row.aweme_id ?? row.awemeId;
        if (id == null || String(id) !== identity) return null;
        const video = row.video || {};
        const images = row.images || row.image_post_info?.images || row.imagePostInfo?.images || [];
        return {
          aweme_id: identity,
          desc: typeof row.desc === 'string' ? row.desc.slice(0, 256000) : '',
          author: (row.author && (row.author.nickname || row.author.unique_id)) || '',
          create_time: row.create_time ?? row.createTime ?? null,
          statistics: row.statistics || {},
          images: Array.isArray(images) ? images.slice(0, 61).map(address) : [],
          video: { cover: address(video.cover || video.origin_cover || video.originCover) }
        };
      };
      const roots = [window.__SIYE_READING_DETAIL, window._ROUTER_DATA, window.__INITIAL_STATE__, window.__NEXT_DATA__];
      for (const script of [...document.querySelectorAll('script[type="application/json"], script#RENDER_DATA, script#__NEXT_DATA__')].slice(0, 12)) {
        const text = script.textContent || '';
        if (text.length > 2 * 1024 * 1024) continue;
        try { roots.push(JSON.parse(script.id === 'RENDER_DATA' ? decodeURIComponent(text) : text)); } catch (_) {}
      }
      const seen = new Set(); let count = 0;
      const visit = (node, depth) => {
        if (!node || typeof node !== 'object' || seen.has(node) || depth > 18 || ++count > 12000) return null;
        seen.add(node);
        const matched = normalize(node);
        if (matched) return matched;
        for (const key of Object.keys(node).slice(0, 200)) {
          const value = visit(node[key], depth + 1);
          if (value) return value;
        }
        return null;
      };
      for (const root of roots) {
        const found = visit(root, 0);
        if (found) return JSON.stringify({ id: identity, complete: true, challenge, loginVisible, data: found });
      }
      const title = document.querySelector('h1')?.innerText?.trim() || '';
      return JSON.stringify({
        id: identity, complete: false, challenge, loginVisible,
        domTitle: title,
        notice: challenge ? '抖音要求完成安全验证' : '抖音页面未返回这条视频的详情，请前往官方页面查看'
      });
    })()
    """#

    /// 读取抖音热榜（`iesdouyin` 公开接口，匿名可用）。
    public static let extractTrending = #"""
    (() => {
      const body = document.body?.innerText || '';
      return JSON.stringify({ challenge: /完成验证|拖动滑块|访问过于频繁/.test(body) });
    })()
    """#
}

public enum WebCommentScript {
    /// 仅读取当前作品已呈现的评论。未出现列表和明确空态时不推断评论数。
    public static let visible = #"""
    (() => {
      const visible = e => !!e && e.getBoundingClientRect().width > 0 && e.getBoundingClientRect().height > 0
        && getComputedStyle(e).visibility !== 'hidden' && getComputedStyle(e).opacity !== '0';
      const xhs = /(^|\.)xiaohongshu\.com$/.test(location.hostname);
      const match = xhs
        ? location.pathname.match(/^\/(?:explore|search_result|discovery\/item)\/([a-f0-9]{24})\/?$/i)
        : location.pathname.match(/^\/(?:video|note)\/(\d{8,24})\/?$/);
      if (!match) return JSON.stringify({url:location.href});
      const containers = xhs ? '.comments-container,.comments-el,.comments-list,[data-testid=comments]'
                             : '[data-e2e=comment-list],[data-e2e=comment-container],[data-e2e=comment-area]';
      const root = [...document.querySelectorAll(containers)].find(visible);
      const challenge = [...document.querySelectorAll('[id*=captcha],[class*=captcha],[class*=verify-wrap]')].some(visible);
      const loginVisible = [...document.querySelectorAll('input[placeholder*=手机号],input[type=password]')].some(visible)
        || /登录后.*(?:查看|展开)评论/.test(root?.innerText || '');
      const rows = [];
      if (root) {
        const selector = xhs ? '.comment-item' : '[data-e2e=comment-item]';
        const replyList = '.reply-container,.reply-list,.replies,.sub-comments,.sub-comment-list,[data-e2e=comment-reply-list]';
        const candidates = [...root.querySelectorAll(selector)]
          .filter(el => visible(el) && !el.closest('[hidden],[aria-hidden=true]')).slice(0,90);
        const key = raw => {
          const id = String(raw ?? '').trim().replace(/^comment[-_]/, '');
          return id.length <= 160 && id !== '0' ? id : '';
        };
        const ids = new Map(candidates.map((el, i) =>
          [el, key(el.getAttribute('data-comment-id') || el.id) || 'visible-' + i]));

        // 有些网页把楼中楼渲染为同级节点。只用当前笔记的编号关系，不读未展示的评论正文。
        const links = new Map();
        if (xhs) {
          const unwrap = v => v?._rawValue ?? v?._value ?? v?.value ?? v;
          const note = unwrap(window.__INITIAL_STATE__?.note);
          const active = unwrap(note?.currentNoteId);
          if (active && String(active).toLowerCase() !== match[1].toLowerCase()) {
            return JSON.stringify({url:location.href,challenge,loginVisible});
          }
          const entry = unwrap(unwrap(note?.noteDetailMap)?.[match[1]]);
          const list = unwrap(unwrap(entry?.comments)?.list);
          for (const parent of Array.isArray(list) ? list.slice(0,90) : []) {
            const threadID = key(parent?.id);
            const children = unwrap(parent?.subComments ?? parent?.sub_comments);
            if (!threadID || !Array.isArray(children)) continue;
            for (const child of children.slice(0,90)) {
              const target = child?.targetComment ?? child?.target_comment;
              if (child?.id) links.set(key(child.id), {threadID, parentID:key(target?.id)});
            }
          }
        }

        // 只读该行自己的作者和正文，避免缺少正文的父节点借用第一条回复。
        const text = (el, path) => {
          const node = [...el.querySelectorAll(path)].find(n => n.closest(selector) === el && visible(n));
          return (node?.innerText || '').trim();
        };
        for (const el of candidates) {
          const message = xhs ? (text(el, '.content .note-text') || text(el, '.content')) :
            text(el, '[data-e2e=comment-content],[data-e2e=comment-text],.comment-content');
          if (!message) continue;
          const author = text(el, xhs ? '.author .name,.author a,.name' :
            '[data-e2e=comment-author],[data-e2e=comment-user-name],a[href*="/user/"]');
          const id = ids.get(el);
          const link = links.get(id);
          const group = el.closest('.parent-comment');
          const replies = el.closest(replyList);
          const previous = replies?.previousElementSibling;
          const nested = el.parentElement?.closest(selector);
          const head = group?.matches(selector) ? group : group?.querySelector(selector);
          const adjacent = previous?.matches(selector) ? previous : previous?.matches('.parent-comment') ? previous.querySelector(selector) : null;
          const owner = head && head !== el && !head.closest(replyList) ? head : adjacent;
          const threadID = key(el.dataset.rootCommentId || el.dataset.rootId) || link?.threadID || ids.get(owner);
          const parentID = key(el.dataset.targetCommentId || el.dataset.replyToId || el.dataset.parentCommentId || el.dataset.parentId)
            || link?.parentID || ids.get(nested);
          const replyTo = text(el, '.reply-to,.reply-user,.target-user,[data-e2e=reply-user-name]').replace(/^回复\s*@?/, '');
          const isReply = !!(replies || nested || owner || el.matches('.comment-item-sub,.sub-comment'));
          rows.push({id, text:message.slice(0,8000), author:author.slice(0,100),
                     threadID, parentID, replyTo:replyTo.slice(0,100), isReply});
        }
      }
      const empty = !!root && rows.length === 0 && /暂无评论|还没有评论/.test(root.innerText);
      return JSON.stringify({id:match[1],url:location.href,items:rows,empty,challenge,loginVisible});
    })()
    """#
}
