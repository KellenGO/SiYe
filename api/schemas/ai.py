"""Only public post fields can enter a new selection-based conversation."""

from typing import Literal

from pydantic import BaseModel, ConfigDict, Field


class AiSelectedPost(BaseModel):
    model_config = ConfigDict(extra="forbid")
    platform: Literal["xhs", "douyin", "bilibili", "zhihu"]
    content_id: str = Field(min_length=1, max_length=64, pattern=r"^[A-Za-z0-9]+$")
    content_type: Literal["answer", "article", "note", "video", "zvideo"]
    url: str = Field(min_length=1, max_length=2000)
    title: str = Field(max_length=512)
    author: str | None = Field(default=None, max_length=200)
    published_at: str | None = Field(default=None, max_length=64)
    snippet: str | None = Field(default=None, max_length=4000)
    cover_url: str | None = Field(default=None, max_length=4096)
    metrics: dict[str, int] = Field(default_factory=dict, max_length=16)
    duration_seconds: int | None = Field(default=None, ge=0)
    discovery_group: Literal["previous", "fresh"] | None = None

    def as_result(self) -> dict:
        from ..services.reading_content import reading_image, reading_reference
        from ..services.reading_media import media_url
        from ..services.reading_platforms import platform_reference

        if self.platform == "zhihu":
            if self.content_type == "zvideo" and self.content_id.isdigit() and len(self.content_id) <= 30:
                url = f"https://www.zhihu.com/zvideo/{self.content_id}"
                if self.url.split("?")[0].rstrip("/") != url:
                    raise ValueError("invalid video")
            else:
                url = reading_reference(self.content_type, self.content_id, self.url)
            cover = reading_image(self.cover_url or "") or None
        else:
            url = platform_reference(self.platform, self.content_type, self.content_id, self.url)
            cover = media_url(self.platform, self.cover_url)
        return {**self.model_dump(), "url": url, "cover_url": cover, "rank": 0}
