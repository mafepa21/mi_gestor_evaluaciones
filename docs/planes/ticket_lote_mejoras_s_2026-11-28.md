# Lote de tickets S · 2026-11-28

Aprobado por el docente como lote («aprobado», 2026-11-28). Cada ticket va en su rama `codex/…` y su PR; el docente fusiona.

## S1 · Pruebas que leen documentos personales, solo bajo petición
- Alcance: las 5 pruebas de `LearningSituationDocumentImportTests.swift` que leen Word del Escritorio/Documentos pasan a `XCTSkip` salvo `MIGESTOR_PERSONAL_DOCS=1`.
- Criterios: la suite Swift sale sin el «1 fallo ajeno» de cada PR.
- Validación: `xcodebuild test -scheme MiGestorPlannerTests` (macOS).

## S2 · Ignorar `.xlsx`/`.xls`/`.docx` sueltos en la raíz
- Alcance: `.gitignore`, solo patrones de raíz.
- Criterios: `git status` deja de mostrarlos; ninguno estaba versionado.
- Validación: `git check-ignore -v` sobre los archivos actuales.

## S3 · Bóveda de secretos en memoria en la copia aislada
- Alcance: solo DEBUG y solo con la señal de pruebas que ya usa `AppleBridgeBootstrap` (`XCTestConfigurationFilePath`): clave en memoria y archivo propio. Nunca toca el Llavero ni la bóveda real. `AppSecretVault.swift` + prueba.
- Criterios: la copia aislada abre sin pedir permiso del Llavero; la app normal no cambia; la bóveda real no cambia (fecha y tamaño antes/después).
- Validación: pruebas de la bóveda, `./scripts/verify_apple_builds.sh`, lanzar la copia aislada. Revisión `security` antes de la PR.

## S4 · QA en el Mac con alumnado inventado
- Alcance: con S3, probar Lesiones con fecha, Alumnos invisibles y Grupos por nivel en la copia aislada; capturas solo de la ventana. Sin tocar código.
- Criterios: informe con capturas; cada fallo queda como ticket S para aprobar.
- Validación: el informe.

Fuera del lote: cualquier pantalla nueva (necesita maqueta aprobada).
