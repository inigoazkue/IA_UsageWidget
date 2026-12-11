# IA Usage Widget

Ventanita flotante para Windows que muestra de un vistazo cuánto llevas gastado de los límites de tu plan de **Claude** y de **ChatGPT (Codex)**. Es un script de PowerShell con WPF: no hay que instalar nada.

Versión actual: **1.0.2** (ver [CHANGELOG](CHANGELOG.md)). También aparece en el menú del clic derecho.

## Qué muestra

- % gastado de la ventana de **5 horas** y de la **semanal**, y cuánto falta para que se reinicien.
- Colores: verde por debajo del 60 %, ámbar desde el 60 %, rojo desde el 85 %.
- El email de la cuenta conectada junto a cada título.
- Se actualiza cada 2 minutos (`refreshSeconds`).

## Uso

1. Descarga o clona el repositorio en una carpeta tuya (mejor que `Program Files`, para que pueda guardar su configuración).
2. Si Windows marcó los archivos como descargados, desbloquéalos una vez:
   ```powershell
   Get-ChildItem "RUTA\IA_UsageWidget" | Unblock-File
   ```
3. Doble clic en `Iniciar widget.vbs`.

Si no arranca, usa `Iniciar con consola (diagnostico).cmd`, que muestra los errores, y revisa `%TEMP%\usagewidget-startup.log`.

### Interacción

Por defecto es una **capa semitransparente que no captura el ratón**: los clics pasan a lo que hay detrás.

| Acción | Cómo |
| --- | --- |
| Hacerla opaca e interactiva | Cursor encima + mantener **Ctrl** |
| Mover | Con Ctrl, arrastrar (la posición se guarda) |
| Replegar una IA | Con Ctrl, clic en su título |
| Minimizar a píldora | Con Ctrl, botón `_` |
| Menú (actualizar, config, abrir páginas de uso, versión, salir) | Con Ctrl, clic derecho |

Mientras arrastras o tienes el menú abierto, se mantiene interactiva aunque sueltes Ctrl.

### Arranque con Windows

`Win+R`, escribe `shell:startup` y pon ahí un acceso directo a `Iniciar widget.vbs`. No necesita permisos de administrador.

## Configuración

Copia `config.example.json` como `config.json` (se crea solo al arrancar) y edita:

| Clave | Descripción |
| --- | --- |
| `claudeSessionKey` | Solo si no usas Claude Code: cookie `sessionKey` de claude.ai |
| `refreshSeconds` | Cada cuántos segundos se actualiza (mínimo 30; el endpoint de Claude limita las peticiones, se recomienda 60 o más) |
| `idleOpacity` | Opacidad sin Ctrl (0.1 casi invisible, 1 opaca) |
| `minimized`, `collapsedClaude`, `collapsedChatGPT` | Estado guardado de la ventana |
| `left`, `top` | Posición guardada |

`config.json` está en `.gitignore` porque puede contener tu cookie. **No lo compartas.**

## De dónde salen los datos

- **Claude:** credenciales de Claude Code en `%USERPROFILE%\.claude\.credentials.json` (o `CLAUDE_CONFIG_DIR`). El token dura unas 8 horas; al caducar, el widget ejecuta `claude -p` oculto (una petición mínima, como máximo una vez por hora) para que Claude Code lo renueve. Si `claude` no está en el PATH, usa Claude Code en una terminal. Sin Claude Code, usa la cookie `claudeSessionKey`.
- **ChatGPT:** sesión de Codex en `%USERPROFILE%\.codex\auth.json`, consultando los límites del plan a chatgpt.com; si falla, el último dato de los logs de Codex. El chat web de ChatGPT no tiene un contador público: lo que se ve son los límites de Codex.

## Aviso

Los endpoints de uso de claude.ai y chatgpt.com **no son APIs oficiales** y pueden cambiar. Si dejan de funcionar, el widget muestra el error en ámbar en lugar de los datos. Proyecto no afiliado a Anthropic ni a OpenAI.

## Requisitos

Windows 10/11 con Windows PowerShell 5.1 (incluido) en modo `FullLanguage`.
