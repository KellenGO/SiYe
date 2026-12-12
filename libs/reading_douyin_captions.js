// Keep only native caption addresses and chapter titles for the matched AI source.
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
  for (const tracks of [video.caption_list, video.subtitle_list, row.subtitles]) list(tracks).forEach(add);
  const chapter_list = list(row.chapter_list || row.chapterList).map(item => {
    const title = item?.desc || item?.title;
    return {desc: typeof title === 'string' ? title.slice(0, 240) : '', timestamp: Number(item?.timestamp) || 0};
  });
  return {subtitles, chapter_list};
}
