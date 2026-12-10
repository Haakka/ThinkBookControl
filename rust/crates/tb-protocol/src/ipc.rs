use serde::{Deserialize, Serialize};

use crate::{
    AutoCoProbeMode, CooperativeConfig, CpuTuningConfig, CpuTuningReadback, DaemonConfig,
    FanCurvePoint, FanSmoothingConfig, GpuProcessUsage, ScenarioProfile, TelemetrySnapshot,
};

macro_rules! ipc_methods {
    ($($variant:ident => $name:literal),+ $(,)?) => {
        #[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
        pub enum IPCMethod {
            $(#[serde(rename = $name)] $variant),+
        }

        impl IPCMethod {
            pub const ALL: [Self; 27] = [$(Self::$variant),+];

            pub const fn as_str(self) -> &'static str {
                match self { $(Self::$variant => $name),+ }
            }
        }
    };
}

ipc_methods! {
    GetStatus => "getStatus",
    GetGpuProcesses => "getGpuProcesses",
    SubscribeTelemetry => "subscribeTelemetry",
    SetProfile => "setProfile",
    SaveCustomProfile => "saveCustomProfile",
    DeleteCustomProfile => "deleteCustomProfile",
    SetManualFan => "setManualFan",
    ClearManualFan => "clearManualFan",
    TriggerTurboBlast => "triggerTurboBlast",
    CancelTurboBlast => "cancelTurboBlast",
    UpdateProfileCurve => "updateProfileCurve",
    ApplyCpuTuning => "applyCpuTuning",
    ConfirmTrialMode => "confirmTrialMode",
    CancelTrialMode => "cancelTrialMode",
    SetBiosCoTakeover => "setBiosCoTakeover",
    StartAutoCoProbe => "startAutoCoProbe",
    CancelAutoCoProbe => "cancelAutoCoProbe",
    ApplyAutoCoRecommendation => "applyAutoCoRecommendation",
    DismissAutoCoResult => "dismissAutoCoResult",
    ReleaseAutoEc => "releaseAutoEC",
    ResetCpuCoZero => "resetCpuCoZero",
    ExportDiagnostics => "exportDiagnostics",
    SetCooperativeConfig => "setCooperativeConfig",
    ClearFaultLatch => "clearFaultLatch",
    GetCpuTuningReadback => "getCpuTuningReadback",
    SetCpuBoostLimit => "setCpuBoostLimit",
    TestCpuBoostLimit => "testCpuBoostLimit",
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum IpcId {
    Number(#[serde(deserialize_with = "deserialize_numeric_id")] i64),
    String(String),
}

fn deserialize_numeric_id<'de, D: serde::Deserializer<'de>>(d: D) -> Result<i64, D::Error> {
    #[derive(Deserialize)]
    #[serde(untagged)]
    enum NumericId {
        Integer(i64),
        Float(f64),
    }

    match NumericId::deserialize(d)? {
        NumericId::Integer(integer) => Ok(integer),
        NumericId::Float(float) => crate::wire::exact_i64(float)
            .ok_or_else(|| serde::de::Error::custom("IPC id must fit in a signed 64-bit integer")),
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IpcParameters {
    #[serde(rename = "profileID", skip_serializing_if = "Option::is_none")]
    pub profile_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub profile: Option<ScenarioProfile>,
    #[serde(rename = "fan1RPM", skip_serializing_if = "Option::is_none")]
    pub fan1_rpm: Option<i64>,
    #[serde(rename = "fan2RPM", skip_serializing_if = "Option::is_none")]
    pub fan2_rpm: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub seconds: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_curve: Option<Vec<FanCurvePoint>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_curve: Option<Vec<FanCurvePoint>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub smoothing: Option<FanSmoothingConfig>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_tuning: Option<CpuTuningConfig>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub enabled: Option<bool>,
    #[serde(rename = "boostLimitMHz", skip_serializing_if = "Option::is_none")]
    pub boost_limit_mhz: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mode: Option<AutoCoProbeMode>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub apply_all_profiles: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cooperative: Option<CooperativeConfig>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct IpcRequest {
    pub jsonrpc: String,
    pub id: IpcId,
    /// Keep unknown method names decodable so a server can return method-not-found.
    pub method: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub params: Option<IpcParameters>,
}

impl IpcRequest {
    pub fn new(id: IpcId, method: IPCMethod, params: Option<IpcParameters>) -> Self {
        Self {
            jsonrpc: "2.0".into(),
            id,
            method: method.as_str().into(),
            params,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, thiserror::Error)]
#[error("{message}")]
pub struct IpcError {
    pub code: i64,
    pub message: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub data: Option<Box<TelemetrySnapshot>>,
}

impl IpcError {
    pub const INVALID_PARAMETERS: i64 = -32602;
    pub const UNAVAILABLE: i64 = -32000;

    pub fn invalid_parameters(message: impl Into<String>) -> Self {
        Self {
            code: Self::INVALID_PARAMETERS,
            message: message.into(),
            data: None,
        }
    }

    pub fn unavailable(message: impl Into<String>) -> Self {
        Self {
            code: Self::UNAVAILABLE,
            message: message.into(),
            data: None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IpcAcknowledgement {
    pub status: TelemetrySnapshot,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub profiles: Option<Vec<ScenarioProfile>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub config: Option<DaemonConfig>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_processes: Option<Vec<GpuProcessUsage>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_tuning_readback: Option<CpuTuningReadback>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub subscribed: Option<bool>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct IpcResponse {
    pub jsonrpc: String,
    pub id: Option<IpcId>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub result: Option<IpcAcknowledgement>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<IpcError>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct IpcEvent {
    pub jsonrpc: String,
    pub method: TelemetryMethod,
    pub params: TelemetrySnapshot,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum TelemetryMethod {
    Telemetry,
}

impl IpcEvent {
    pub fn new(params: TelemetrySnapshot) -> Self {
        Self {
            jsonrpc: "2.0".into(),
            method: TelemetryMethod::Telemetry,
            params,
        }
    }
}
