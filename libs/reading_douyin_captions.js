// Keep only native caption addresses, timed text and chapters for the matched AI source.
row => {
  const list = value => Array.isArray(value) ? value.slice(0, 50) : [];
  const video = row.video || {};
  const subtitles = [];
  const add = track => {
    const address = track?.url || track?.Url || track?.subtitle_url || track?.subtitleUrl;
    const language = track?.language || track?.lang || track?.LanguageCodeName;
    const urls = typeof address === 'string' ? [address] : list(address?.url_list || address?.urlList);
    for (const url of urls) {
      if (subtitles.length >= 16) break;
      if (typeof url === 'string' && url.length <= 4096 && /^(?:https?:)?\/\//.test(url)) {
        subtitles.push({url, lang: typeof language === 'string' ? language.slice(0, 32) : ''});
      }
    }
  };
  list(video.cla_info?.caption_infos || video.claInfo?.captionInfos).forEach(add);
  list(video.subtitleInfos).forEach(add);
  for (const sticker of list(row.interaction_stickers || row.interactionStickers)) {
    list(sticker?.auto_video_caption_info?.auto_captions || sticker?.autoVideoCaptionInfo?.autoCaptions).forEach(add);
  }
  const cues = [];
  let remaining = 64000;
  let truncated = row.subtitles_truncated === true;
  for (const tracks of [video.caption_list, video.subtitle_list, row.subtitles]) {
    if (!Array.isArray(tracks)) continue;
    list(tracks).forEach(add);
    // The observer's projection passes through this function again when the page is read.
    if (tracks.length > 1016) truncated = true;
    for (const cue of tracks.slice(0, 1016)) {
      const text = cue?.text || cue?.content;
      if (typeof text !== 'string' || !text.trim()) continue;
      const ms = cue.start_time != null && cue.end_time != null;
      const from = ms ? cue.start_time : cue.from ?? cue.start;
      const to = ms ? cue.end_time : cue.to ?? cue.end;
      if (from == null || to == null) continue;
      const start = Number(from) / (ms ? 1000 : 1);
      const end = Number(to) / (ms ? 1000 : 1);
      if (!Number.isFinite(start) || !Number.isFinite(end) || start < 0 || end < start) continue;
      if (cues.length >= 1000 || text.length > remaining) { truncated = true; break; }
      cues.push({text, start, end});
      remaining -= text.length;
    }
  }
  const chapter_list = list(row.chapter_list || row.chapterList).map(item => {
    const title = item?.desc || item?.title;
    return {desc: typeof title === 'string' ? title.slice(0, 240) : '', timestamp: Number(item?.timestamp) || 0};
  });
  return {subtitles: [...subtitles, ...cues], subtitles_truncated: truncated, chapter_list};
}
