"""Core AI Mode and AI model configuration API routes."""

from __future__ import annotations

import json
from typing import List, Optional

from fastapi import APIRouter, Depends, HTTPException, Query
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, Field, StrictBool

from .local_guard import local_request as _local_request
from ..services.ai_config import ai_config
from ..services.ai_llm import test_connection
from ..schemas.ai import AiSelectedPost
from ..services.ai_mode import MAX_SELECTED_SOURCES, AiConflictError, AiValidationError, ai_mode_service

ai_router = APIRouter(prefix="/api/ai", tags=["ai"], dependencies=[Depends(_local_request)])


class AiConfigRequest(BaseModel):
    base_url: str = Field(..., min_length=1, max_length=500)
    model: str = Field(..., min_length=1, max_length=200)
    api_key: Optional[str] = Field(default=None, max_length=4096)
    reasoning_effort: Optional[str] = Field(default="")
    vision_enabled: Optional[StrictBool] = None
    name: Optional[str] = Field(default="", max_length=60)
    profile_id: Optional[str] = Field(default=None, max_length=64)


class AiAskRequest(BaseModel):
    question: str = Field(..., min_length=1, max_length=500)
    platforms: List[str] = Field(..., min_length=1)
    conversation_id: Optional[str] = Field(default=None, max_length=64)
    selection: Optional[List[AiSelectedPost]] = Field(default=None, min_length=1, max_length=MAX_SELECTED_SOURCES)
    expand_search: StrictBool = False


@ai_router.get("/config")
async def get_ai_config():
    try:
        return ai_config.public()
    except ValueError as err:
        raise HTTPException(status_code=400, detail=str(err)) from None


@ai_router.put("/config")
async def save_ai_config(body: AiConfigRequest):
    try:
        return ai_config.save(
            base_url=body.base_url,
            model=body.model,
            api_key=body.api_key,
            reasoning_effort=body.reasoning_effort,
            vision_enabled=body.vision_enabled,
            name=body.name,
            profile_id=body.profile_id,
        )
    except ValueError as err:
        raise HTTPException(status_code=400, detail=str(err)) from None


@ai_router.delete("/config")
async def clear_ai_config():
    return ai_config.delete()


@ai_router.post("/config/test")
async def test_ai_config(body: AiConfigRequest):
    try:
        pub = ai_config.save(
            base_url=body.base_url,
            model=body.model,
            api_key=body.api_key,
            reasoning_effort=body.reasoning_effort,
            vision_enabled=body.vision_enabled,
            name=body.name,
            profile_id=body.profile_id,
        )
        creds = ai_config.credentials(body.profile_id or pub.get("active_id"))
        return await test_connection(creds)
    except ValueError as err:
        raise HTTPException(status_code=400, detail=str(err)) from None


@ai_router.post("/config/profiles")
async def create_ai_profile(body: AiConfigRequest):
    try:
        return ai_config.save_profile(
            base_url=body.base_url,
            model=body.model,
            api_key=body.api_key,
            reasoning_effort=body.reasoning_effort,
            vision_enabled=body.vision_enabled,
            name=body.name,
            profile_id=None,
            activate=True,
        )
    except ValueError as err:
        raise HTTPException(status_code=400, detail=str(err)) from None


@ai_router.put("/config/profiles/{profile_id}")
async def update_ai_profile(profile_id: str, body: AiConfigRequest):
    try:
        return ai_config.save_profile(
            base_url=body.base_url,
            model=body.model,
            api_key=body.api_key,
            reasoning_effort=body.reasoning_effort,
            vision_enabled=body.vision_enabled,
            name=body.name,
            profile_id=profile_id,
            activate=False,
        )
    except ValueError as err:
        raise HTTPException(status_code=400, detail=str(err)) from None


@ai_router.post("/config/profiles/{profile_id}/activate")
async def activate_ai_profile(profile_id: str):
    try:
        return ai_config.activate_profile(profile_id)
    except ValueError as err:
        raise HTTPException(status_code=400, detail=str(err)) from None


@ai_router.post("/config/profiles/{profile_id}/test")
async def test_saved_ai_profile(profile_id: str):
    try:
        creds = ai_config.credentials(profile_id)
        return await test_connection(creds)
    except ValueError as err:
        raise HTTPException(status_code=400, detail=str(err)) from None


@ai_router.delete("/config/profiles/{profile_id}")
async def delete_ai_profile(profile_id: str):
    try:
        return ai_config.delete_profile(profile_id)
    except ValueError as err:
        raise HTTPException(status_code=400, detail=str(err)) from None


@ai_router.get("/conversations")
def list_ai_conversations(q: str = Query(default="", max_length=100)):
    return {"items": ai_mode_service.store.list_conversations(query=q)}


@ai_router.get("/conversations/{conv_id}")
async def get_ai_conversation(conv_id: str):
    try:
        conv = ai_mode_service.store.get_conversation(conv_id)
    except ValueError as err:
        raise HTTPException(status_code=400, detail=str(err)) from None
    if conv is None:
        raise HTTPException(status_code=404, detail="对话不存在")
    sources = [{k: v for k, v in s.items() if k != "context_text"} for s in (conv.get("sources") or [])]
    public = {**conv, "sources": sources}
    if "selection" in conv:
        public["selection"] = [
            {key: post[key] for key in ("platform", "content_id", "title", "discovery_group") if post.get(key) is not None}
            for post in conv["selection"]
        ]
    return public


@ai_router.delete("/conversations/{conv_id}")
async def delete_ai_conversation(conv_id: str):
    try:
        deleted = await ai_mode_service.delete_conversation(conv_id)
    except AiConflictError as err:
        raise HTTPException(status_code=409, detail=str(err)) from None
    except ValueError as err:
        raise HTTPException(status_code=400, detail=str(err)) from None
    if not deleted:
        raise HTTPException(status_code=404, detail="对话不存在")
    return {"deleted": True}


@ai_router.post("/ask")
async def ask_ai(body: AiAskRequest):
    try:
        return await ai_mode_service.start_ask(
            question=body.question,
            platforms=body.platforms,
            conversation_id=body.conversation_id,
            selection=body.selection,
            expand_search=body.expand_search,
        )
    except AiConflictError as err:
        raise HTTPException(status_code=409, detail=str(err)) from None
    except AiValidationError as err:
        raise HTTPException(status_code=400, detail=str(err)) from None


@ai_router.get("/runs")
async def list_active_ai_runs():
    return {"items": ai_mode_service.list_active_runs()}


@ai_router.get("/runs/{run_id}")
async def get_ai_run(run_id: str):
    run = ai_mode_service.get_run(run_id)
    if run is None:
        raise HTTPException(status_code=404, detail="任务不存在或已过期")
    return run


@ai_router.get("/runs/{run_id}/stream")
async def stream_ai_run(run_id: str):
    run = ai_mode_service.get_run(run_id)
    if run is None:
        raise HTTPException(status_code=404, detail="任务不存在或已过期")

    async def event_stream():
        async for event in ai_mode_service.subscribe(run_id):
            payload = json.dumps(event, ensure_ascii=False, allow_nan=False)
            yield f"data: {payload}\n\n"

    return StreamingResponse(
        event_stream(),
        media_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "X-Accel-Buffering": "no",
        },
    )


@ai_router.post("/runs/{run_id}/cancel")
async def cancel_ai_run(run_id: str):
    cancelled = await ai_mode_service.cancel_run(run_id)
    return {"cancelled": cancelled}


@ai_router.post("/conversations/{conv_id}/turns/{turn_id}/retry")
async def retry_ai_turn(conv_id: str, turn_id: str):
    try:
        return await ai_mode_service.retry_turn(conv_id, turn_id)
    except AiConflictError as err:
        raise HTTPException(status_code=409, detail=str(err)) from None
    except AiValidationError as err:
        raise HTTPException(status_code=400, detail=str(err)) from None
