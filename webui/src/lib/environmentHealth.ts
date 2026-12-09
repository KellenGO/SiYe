export interface EnvironmentHealth {
  status: "ok";
  environment_status: "ok" | "degraded";
  backend_available: boolean;
  version: string;
  api_version: string;
  web_version: string | null;
  version_match: boolean | null;
  browser_available: boolean;
  browser_backend: string | null;
  redis_required: boolean;
  redis_available: boolean | null;
}
