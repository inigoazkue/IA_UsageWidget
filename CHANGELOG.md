# Changelog

Todos los cambios relevantes de este proyecto se documentan aquí.
Formato basado en [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/) y versionado [SemVer](https://semver.org/lang/es/).

## [1.1.0] - 2026-12-11

### Añadido
- Animaciones suaves (curva ease-in-out de 240 ms y fundido del contenido) al replegar, desplegar, minimizar y restaurar.
- Dirección del plegado según la posición: si la ventana está pegada al borde inferior de su pantalla (p. ej. sobre la barra de tareas) se pliega y despliega hacia arriba con el borde inferior fijo; en cualquier otro caso, hacia abajo.
- Nueva opción `hoverOpacity` (0.06 por defecto): con el cursor encima y sin Ctrl la ventana queda casi transparente para ver lo que hay detrás.

### Cambiado
- Replegar/desplegar una IA ahora solo se hace con la flechita (con zona de clic mayor y resaltado al pasar el cursor); el resto de la fila del título sirve para arrastrar la ventana sin plegarla por error.

### Corregido
- La ventana se podía quedar oculta detrás de la barra de tareas: ahora se reafirma «siempre encima» cada segundo y se mantiene dentro del escritorio virtual (también tras arrastrar y al cambiar de tamaño).

## [1.0.3] - 2026-12-11

### Cambiado
- La píldora minimizada y las secciones replegadas muestran ahora «% de 5 h / % de la semana» (cada uno con su color) en lugar de solo el porcentaje más alto.

## [1.0.2] - 2026-12-11

### Añadido
- Renovación automática del token de Claude Code: si está caducado, el widget lanza `claude -p` oculto (una petición mínima, como máximo una vez por hora) para que el cliente oficial lo renueve, y vuelve a leer las credenciales.

### Corregido
- Con el token caducado el servidor responde 429 (no 401); ahora se detecta antes de llamar y se muestra «Token de Claude Code caducado».
- Error `429 Too Many Requests` de Claude con refrescos cortos: ahora se conservan los últimos datos buenos (con la nota «datos anteriores») y los reintentos se espacian automáticamente (doblando el intervalo hasta 15 min) hasta que el servidor responde.

## [1.0.1] - 2026-12-10

### Cambiado
- El texto «actualizado» muestra también los segundos (`HH:mm:ss`) cuando `refreshSeconds` es menor de 60.

## [1.0.0] - 2026-12-10

Primera versión publicada.

### Añadido
- Ventana flotante siempre visible con los límites del plan de **Claude** (ventana de 5 h y semanal) y de **ChatGPT/Codex**, con barras verde/ámbar/roja (umbrales 60 % y 85 %) y tiempo hasta el reinicio.
- Claude: lectura automática de las credenciales de Claude Code (`~/.claude/.credentials.json` o `CLAUDE_CONFIG_DIR`); alternativa con cookie `claudeSessionKey` en `config.json`.
- ChatGPT: límites de Codex mediante la sesión de `~/.codex/auth.json`, con respaldo a los logs de Codex.
- Email de la cuenta conectada junto a cada título.
- Replegar cada IA con clic en su título y minimizar todo a una píldora con los porcentajes.
- Modo capa transparente: por defecto la ventana es semitransparente (`idleOpacity`) y deja pasar el ratón; con el cursor encima y **Ctrl** pulsado se vuelve opaca e interactiva.
- Versión visible en el menú del clic derecho.
- Registro de arranque por etapas en `%TEMP%\usagewidget-startup.log` para diagnosticar problemas.
- Lanzadores `Iniciar widget.vbs` (sin consola) e `Iniciar con consola (diagnostico).cmd`.

### Corregido
- La ventana arrancaba con opacidad 0 (invisible) en Windows PowerShell 5.1 por un redondeo de `[math]::Min`.
- La posición guardada se valida entera y, si queda fuera de los monitores, se recoloca arriba a la derecha.
