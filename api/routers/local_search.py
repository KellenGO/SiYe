"""Read-only unified local search endpoint (/api/local-search)."""

from __future__ import annotations

from typing import Any, Dict, Optional

from fastapi import APIRouter, Depends, HTTPException, Query

from .local_guard import local_request as _local_request
from ..services.ai_mode import get_ai_store
from ..services.ai_store import AiStore
from ..services.library_store import LibraryStore, get_library_store
from ..services.local_search import search_local_data
from ..services.remote_favorites_store import RemoteFavoritesStore, get_remote_favorites_store
from ..services.watch_history_store import ViewHistoryStore, get_history_store

local_search_router = APIRouter(
    prefix="/api/local-search",
    tags=["local-search"],
    dependencies=[Depends(_local_request)],
)


@local_search_router.get("")
def query_local_search(
    q: str = Query(default="", max_length=200),
    exclude: str = Query(default="", max_length=200),
    scope: str = Query(default="all", pattern="^(all|favorites|synced|history|notes|ai)$"),
    platform: Optional[str] = Query(default=None),
    limit: int = Query(default=50, ge=1, le=200),
    library_store: LibraryStore = Depends(get_library_store),
    remote_store: RemoteFavoritesStore = Depends(get_remote_favorites_store),
    history_store: ViewHistoryStore = Depends(get_history_store),
    ai_store: AiStore = Depends(get_ai_store),
) -> Dict[str, Any]:
    """Search bookmarks, synced archives, watch history, notes, and AI conversations locally."""
    try:
        return search_local_data(
            query=q,
            exclude=exclude,
            scope=scope,
            platform=platform,
            limit=limit,
            library_store=library_store,
            remote_store=remote_store,
            history_store=history_store,
            ai_store=ai_store,
        )
    except ValueError as err:
        raise HTTPException(status_code=400, detail=str(err)) from None
