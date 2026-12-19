"""WP-B4 Cross-Device Sync B-Path DTOs and re-exported validators & parsers."""
from __future__ import annotations

from typing import Any, Literal
import unicodedata

from pydantic import (
    Field,
    SerializerFunctionWrapHandler,
    StrictStr,
    model_serializer,
    model_validator,
)

from .sync_settled_models import (
    INT32_MAX,
    INT64_MAX,
    CanonicalUUID,
    FeeSnapshotPayload,
    FiniteFloat,
    StrictBool,
    StrictInt,
    SyncError,
    SyncSettledBaseModel,
    TradeOpPayload,
    VALID_PERIODS,
    canonical_json_bytes_text,
    validate_training_set_filename,
)
from .sync_state_chart_constants import (
    MAIN_CHART_STORAGE_REQUIRED_KEYS,
    MAIN_OVERLAY_FIELD_SPECS,
    SUB_PARAM_FIELD_SPECS,
    VALID_B_NAMESPACES,
    VALID_CANDLE_GLYPH_STYLES,
    VALID_CHART_SKINS,
    VALID_COPY_SANITIZATION_MODES,
    VALID_DISPLAY_MODES,
    VALID_INDICATOR_DASH_STYLES,
    VALID_MAIN_INDICATORS,
    VALID_PENDING_SLOTS,
    VALID_SUB_CHART_BAR_STYLES,
    VALID_SUB_CHART_INDICATORS,
    VALID_VWAP_MODES,
)
from .sync_state_chart_specs import (
    validate_and_canonicalize_chart_indicator_config_raw,
    validate_and_canonicalize_drawing_global_defaults_raw,
    validate_and_canonicalize_period_pane_config_raw,
    validate_and_canonicalize_period_pane_state_raw,
)
from .sync_state_validators import (
    INT64_MIN,
    KNOWN_DRAWING_TOOL_TYPES,
    MAX_JSON_DEPTH,
    StrictBase64,
    StrictInt64,
    check_clean_string,
    strict_json_loads,
    validate_lossy_drawing_array_raw,
    validate_strict_json_object_raw,
)

# Compatibility alias for historical callers; new code should use validate_lossy_drawing_array_raw.
_validate_lossy_drawing_array_raw = validate_lossy_drawing_array_raw

PeriodLiteral = Literal["monthly", "weekly", "daily", "60m", "30m", "15m", "5m", "3m", "1m"]

__all__ = [
    "INT64_MIN",
    "INT64_MAX",
    "KNOWN_DRAWING_TOOL_TYPES",
    "MAIN_CHART_STORAGE_REQUIRED_KEYS",
    "MAIN_OVERLAY_FIELD_SPECS",
    "MAX_JSON_DEPTH",
    "SUB_PARAM_FIELD_SPECS",
    "VALID_B_NAMESPACES",
    "VALID_CANDLE_GLYPH_STYLES",
    "VALID_CHART_SKINS",
    "VALID_COPY_SANITIZATION_MODES",
    "VALID_DISPLAY_MODES",
    "VALID_INDICATOR_DASH_STYLES",
    "VALID_MAIN_INDICATORS",
    "VALID_PENDING_SLOTS",
    "VALID_PERIODS",
    "VALID_SUB_CHART_BAR_STYLES",
    "VALID_SUB_CHART_INDICATORS",
    "VALID_VWAP_MODES",
    "canonical_json_bytes_text",
    "strict_json_loads",
    "validate_lossy_drawing_array_raw",
    "SettingsPayload",
    "UnknownTopLevelEntry",
    "WorkingDrawingContainer",
    "SavedDrawingContainer",
    "ReviewArchivePayload",
    "DrawdownPayload",
    "DrawingDefaultStylePayload",
    "PendingTrainingPayload",
    "PendingReplayPayload",
    "PendingStatePayload",
    "SettingsPutRequest",
    "ReviewArchivePutRequest",
    "PendingTrainingPutRequest",
    "PendingReplayPutRequest",
    "PendingStatePutRequest",
    "SyncSettingsItem",
    "SyncReviewArchiveItem",
    "SyncPendingStateItem",
    "SettingsPutResponse",
    "ReviewArchivePutResponse",
    "PendingStatePutResponse",
    "PullStateResponse",
]


class SettingsPayload(SyncSettledBaseModel):
    commissionRate: FiniteFloat = Field(ge=0.0)
    minCommissionEnabled: StrictBool
    displayMode: Literal["system", "light", "dark"]
    initialCapital: FiniteFloat = Field(ge=10_000.0, le=100_000_000.0)
    candleGlyphStyle: Literal[
        "allSolid",
        "hollowUpSolidDown",
        "allHollow",
        "bodyOnlyNoWick",
        "ohlcBar",
        "heikinAshi",
        "tightWaterfallBlocks",
        "roundedCapsule",
        "dumbbell",
        "ellipseBubble",
        "soft3DCylinder",
        "stepRibbonBlocks",
        "extremeEnvelope",
        "openCloseRibbon",
        "closeLineExtremeDots",
        "ecgPathLine",
        "statisticalErrorBar",
        "horizontalDash",
        "directionalChevron",
    ]
    subChartBarStyle: Literal[
        "classicBars",
        "tightGaplessBars",
        "gaplessStepArea",
        "continuousMountain",
        "symmetricZeroWave",
        "compactHeatmapStrip",
        "lollipopPins",
    ]
    chartSkin: Literal["normal", "biReport", "grafana", "inkPaper"]
    copySanitizationMode: Literal["colorsOnly", "neutralTerms"]
    drawingGlobalDefaultsRaw: str
    chartIndicatorConfigRaw: str
    periodPaneConfigRaw: str
    unknownFieldsRaw: str | None = None

    @model_validator(mode="after")
    def _validate_settings_raws(self) -> SettingsPayload:
        self.drawingGlobalDefaultsRaw = validate_and_canonicalize_drawing_global_defaults_raw(
            self.drawingGlobalDefaultsRaw
        )
        self.chartIndicatorConfigRaw = validate_and_canonicalize_chart_indicator_config_raw(
            self.chartIndicatorConfigRaw
        )
        self.periodPaneConfigRaw = validate_and_canonicalize_period_pane_config_raw(
            self.periodPaneConfigRaw
        )
        if self.unknownFieldsRaw is not None:
            self.unknownFieldsRaw = validate_strict_json_object_raw(
                self.unknownFieldsRaw, field_name="unknownFieldsRaw"
            )
        return self


class UnknownTopLevelEntry(SyncSettledBaseModel):
    key: str
    rawValue: str

    @model_validator(mode="after")
    def _validate_entry(self) -> UnknownTopLevelEntry:
        check_clean_string(self.key, context="unknownTopLevel.key")
        check_clean_string(self.rawValue, context="unknownTopLevel.rawValue")
        try:
            decoded_key = strict_json_loads(f'"{self.key}"'.encode())
        except SyncError as exc:
            raise SyncError(
                422,
                "validation_error",
                f"invalid escaped unknownTopLevel.key: {exc.message}",
            ) from exc
        if not isinstance(decoded_key, str):
            raise SyncError(422, "validation_error", "unknownTopLevel.key must decode to string")
        strict_json_loads(self.rawValue.encode())
        return self


def _validate_unknown_top_level_list(
    entries: list[UnknownTopLevelEntry],
) -> list[UnknownTopLevelEntry]:
    seen_nfc: set[str] = set()
    for entry in entries:
        decoded_key = strict_json_loads(f'"{entry.key}"'.encode())
        nfc = unicodedata.normalize("NFC", decoded_key)
        if nfc in ("drawings", "hiddenIds"):
            raise SyncError(
                422,
                "validation_error",
                f"unknownTopLevel key cannot collide with reserved key {nfc!r}",
            )
        if nfc in seen_nfc:
            raise SyncError(
                422,
                "validation_error",
                f"duplicate unknownTopLevel key after NFC normalization: {decoded_key!r}",
            )
        seen_nfc.add(nfc)
    return entries


class WorkingDrawingContainer(SyncSettledBaseModel):
    stepTick: StrictInt64 = Field(ge=0)
    lossyRaw: str
    hiddenIds: list[str]
    unknownTopLevel: list[UnknownTopLevelEntry] = Field(default_factory=list)

    @model_validator(mode="after")
    def _validate_container(self) -> WorkingDrawingContainer:
        self.lossyRaw = validate_lossy_drawing_array_raw(self.lossyRaw)
        for hid in self.hiddenIds:
            check_clean_string(hid, context="hiddenIds[]")
        _validate_unknown_top_level_list(self.unknownTopLevel)
        return self


class SavedDrawingContainer(SyncSettledBaseModel):
    lossyRaw: str
    hiddenIds: list[str]
    unknownTopLevel: list[UnknownTopLevelEntry] = Field(default_factory=list)

    @model_validator(mode="after")
    def _validate_container(self) -> SavedDrawingContainer:
        self.lossyRaw = validate_lossy_drawing_array_raw(self.lossyRaw)
        for hid in self.hiddenIds:
            check_clean_string(hid, context="hiddenIds[]")
        _validate_unknown_top_level_list(self.unknownTopLevel)
        return self


class ReviewArchivePayload(SyncSettledBaseModel):
    working: WorkingDrawingContainer | None = None
    saved: SavedDrawingContainer | None = None
    reviewStateRaw: str | None = None

    @model_validator(mode="after")
    def _validate_archive(self) -> ReviewArchivePayload:
        if self.working is None and self.saved is None:
            raise SyncError(
                422,
                "validation_error",
                "review archive payload must include working and/or saved",
            )
        if self.reviewStateRaw is not None:
            self.reviewStateRaw = validate_strict_json_object_raw(
                self.reviewStateRaw, field_name="reviewStateRaw"
            )
        return self


class DrawdownPayload(SyncSettledBaseModel):
    peakCapital: FiniteFloat = Field(ge=0.0)
    maxDrawdown: FiniteFloat = Field(ge=0.0)


class DrawingDefaultStylePayload(SyncSettledBaseModel):
    lineSubType: Literal["straight", "ray", "segment"]
    lineStyle: Literal["solid", "dash1", "dash2", "dash3", "dash4"]
    thickness: StrictInt = Field(ge=1, le=5)
    colorToken: Literal[
        "red", "orange", "yellow", "green", "cyan", "blue", "purple", "black", "white"
    ]
    labelMode: Literal["hidden", "show", "left", "right"]


class _PendingBasePayload(SyncSettledBaseModel):
    trainingSetFilename: str
    trainingSetSchemaVersion: StrictInt = Field(ge=1, le=INT32_MAX)
    globalTickIndex: StrictInt64 = Field(ge=0)
    upperPeriod: PeriodLiteral
    lowerPeriod: PeriodLiteral
    positionData: StrictBase64
    cashBalance: FiniteFloat = Field(ge=0.0)
    feeSnapshot: FeeSnapshotPayload
    tradeOperations: list[TradeOpPayload]
    lossyRaw: str
    startedAt: StrictInt64 = Field(ge=0)
    accumulatedCapital: FiniteFloat = Field(gt=0.0)
    drawdown: DrawdownPayload
    drawingDefaultStyle: DrawingDefaultStylePayload | None = None
    periodPaneStateRaw: str | None = None
    unknownFieldsRaw: str | None = None
    writerVersion: StrictInt | None = Field(default=None)

    @model_validator(mode="after")
    def _validate_shared_pending(self) -> _PendingBasePayload:
        if self.writerVersion not in (None, 1):
            raise SyncError(422, "validation_error", "writerVersion must be null or 1")
        if self.writerVersion == 1 and self.trainingSetSchemaVersion != 3:
            raise SyncError(
                422,
                "validation_error",
                "writerVersion=1 requires trainingSetSchemaVersion=3",
            )
        if self.trainingSetFilename != self.trainingSetFilename.strip():
            raise SyncError(
                422,
                "validation_error",
                "trainingSetFilename must not have leading or trailing whitespace",
            )
        self.trainingSetFilename = validate_training_set_filename(self.trainingSetFilename)
        self.lossyRaw = validate_lossy_drawing_array_raw(self.lossyRaw)
        if self.periodPaneStateRaw is not None:
            self.periodPaneStateRaw = validate_and_canonicalize_period_pane_state_raw(
                self.periodPaneStateRaw
            )
        if self.unknownFieldsRaw is not None:
            self.unknownFieldsRaw = validate_strict_json_object_raw(
                self.unknownFieldsRaw, field_name="unknownFieldsRaw"
            )
        return self

    @model_serializer(mode="wrap")
    def _serialize_selectively(self, handler: SerializerFunctionWrapHandler) -> dict[str, Any]:
        data = handler(self)
        # Omit ONLY None optional v1 fields so legacy pending digests stay unchanged while keeping
        # explicit null fields (drawingDefaultStyle, periodPaneStateRaw, unknownFieldsRaw, ...).
        if isinstance(data, dict):
            if self.writerVersion is None:
                data.pop("writerVersion", None)
            if isinstance(self, PendingReplayPayload) and self.replaySessionKey is None:
                data.pop("replaySessionKey", None)
        return data


class PendingTrainingPayload(_PendingBasePayload):
    sessionKey: str
    epochClientId: CanonicalUUID | None = None
    epochRevision: StrictInt | None = Field(default=None, ge=1, le=INT32_MAX)

    @model_validator(mode="after")
    def _validate_training_specific(self) -> PendingTrainingPayload:
        check_clean_string(self.sessionKey, context="sessionKey")
        if len(self.sessionKey.strip()) == 0:
            raise SyncError(422, "validation_error", "sessionKey must be non-empty")
        if (self.epochClientId is None) != (self.epochRevision is None):
            raise SyncError(
                422,
                "validation_error",
                "epochClientId and epochRevision must both be present or both be null",
            )
        return self


class PendingReplayPayload(_PendingBasePayload):
    recordClientId: CanonicalUUID
    replaySessionKey: StrictStr | None = Field(default=None)

    @model_validator(mode="after")
    def _validate_replay_specific(self) -> PendingReplayPayload:
        if self.replaySessionKey is not None:
            check_clean_string(self.replaySessionKey, context="replaySessionKey")
            if len(self.replaySessionKey.strip()) == 0:
                raise SyncError(422, "validation_error", "replaySessionKey must be non-empty")
        elif self.writerVersion == 1:
            raise SyncError(
                422,
                "validation_error",
                "writerVersion=1 requires non-empty replaySessionKey",
            )
        return self


PendingStatePayload = PendingTrainingPayload | PendingReplayPayload


class SettingsPutRequest(SyncSettledBaseModel):
    expectedVersion: StrictInt64 = Field(ge=0)
    payload: SettingsPayload


class ReviewArchivePutRequest(SyncSettledBaseModel):
    expectedVersion: StrictInt64 = Field(ge=0)
    payload: ReviewArchivePayload | None


class PendingTrainingPutRequest(SyncSettledBaseModel):
    expectedVersion: StrictInt64 = Field(ge=0)
    payload: PendingTrainingPayload | None


class PendingReplayPutRequest(SyncSettledBaseModel):
    expectedVersion: StrictInt64 = Field(ge=0)
    payload: PendingReplayPayload | None


PendingStatePutRequest = PendingTrainingPutRequest | PendingReplayPutRequest


class SyncSettingsItem(SyncSettledBaseModel):
    version: int
    stateSeq: int
    updatedAt: str
    payload: dict[str, Any]


class SyncReviewArchiveItem(SyncSettledBaseModel):
    archiveId: str
    version: int
    stateSeq: int
    deletedAt: str | None
    updatedAt: str
    payload: dict[str, Any] | None


class SyncPendingStateItem(SyncSettledBaseModel):
    slot: Literal["pending_training", "pending_replay"]
    version: int
    stateSeq: int
    trainingSetFilename: str | None
    trainingSetSchemaVersion: int | None
    updatedAt: str
    payload: dict[str, Any] | None


class SettingsPutResponse(SyncSettledBaseModel):
    version: int
    stateSeq: int
    updatedAt: str
    changed: bool
    settledSeqWatermark: int
    stateSeqWatermark: int
    payload: dict[str, Any]


class ReviewArchivePutResponse(SyncSettledBaseModel):
    archiveId: str
    version: int
    stateSeq: int | None
    deletedAt: str | None
    updatedAt: str | None
    changed: bool
    settledSeqWatermark: int
    stateSeqWatermark: int
    payload: dict[str, Any] | None


class PendingStatePutResponse(SyncSettledBaseModel):
    slot: Literal["pending_training", "pending_replay"]
    version: int
    stateSeq: int | None
    trainingSetFilename: str | None
    trainingSetSchemaVersion: int | None
    updatedAt: str | None
    changed: bool
    settledSeqWatermark: int
    stateSeqWatermark: int
    payload: dict[str, Any] | None


class PullStateResponse(SyncSettledBaseModel):
    settings: SyncSettingsItem | None
    pendingStates: list[SyncPendingStateItem]
    reviewArchives: list[SyncReviewArchiveItem]
    hasMore: bool
    nextCursor: str | None
    latestStateSeq: int
    settledSeqWatermark: int
    snapshotMaxStateSeq: int
    commitStateSeq: int | None
