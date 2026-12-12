.schemaVersion == 1
and .environment == $env
and (.release | test("^v[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.]+)?$"))
and (.sourceCommit | test("^[0-9a-f]{40}$"))
and (.images.frontend.repository == ($reg + "/carta-studio-frontend"))
and (.images.backend.repository == ($reg + "/carta-studio-backend"))
and (.images.frontend.digest | test("^sha256:[0-9a-f]{64}$"))
and (.images.backend.digest | test("^sha256:[0-9a-f]{64}$"))
and (.deploymentConfig.version | test("^[0-9a-f]{12}$"))
and (.deploymentConfig.sha256 | test("^[0-9a-f]{64}$"))
and (.migration.revision | length > 0)
and (.migration.compatibleWithPrevious | type == "boolean")