# Ollama — ThinkPad como cerebro de Viernes

Viernes puede usar un modelo que corre en tu PC con [Ollama](https://ollama.com) (p. ej. `qwen3:8b`) desde el iPhone, por Wi-Fi. No usa
claves ni cuotas de Groq, OpenAI o Gemini, y con Ollama activo **no se envía nada a proveedores externos** (tampoco el enrutador, el cambio
automático ni el modelo de visión de la nube).

## Cómo funciona

- API oficial de Ollama: `POST /api/chat` con streaming (NDJSON), `GET /api/tags` (modelos) y `GET /api/version`.
- `think: false` desactiva el razonamiento de Qwen3 (Ollama ≥ 0.9). Si un modelo o una versión lo rechaza, se reintenta una vez sin ese campo.
  El texto de razonamiento (`thinking` o `<think>`) nunca se muestra.
- Pide `num_ctx` = 8192 por defecto (configurable): el contexto por defecto de Ollama es pequeño y recortaría el prompt de Viernes en silencio.
- Las herramientas usan el protocolo de texto de siempre (`<tool>{…}</tool>`): se ejecutan de verdad y las acciones sensibles siguen pidiendo confirmación.
- Solo se aceptan direcciones de red local (10.x, 172.16–31.x, 192.168.x, 169.254.x, nombres `.local` o el nombre del equipo). **`localhost` y
  `127.0.0.1` se rechazan: en el iPhone son el propio iPhone.** Las direcciones públicas se rechazan siempre.
- El tráfico va por **HTTP sin cifrar** dentro de tu red (Ollama no usa HTTPS). iOS lo permite solo hacia la red local
  (`NSAllowsLocalNetworking`); el resto de la app sigue exigiendo HTTPS.

## Preparar el ThinkPad (una sola vez)

Ollama por defecto solo escucha en `127.0.0.1`. En **PowerShell como administrador**:

```powershell
# 1. El Wi-Fi debe ser una red "Privada" (la regla de firewall de abajo solo vale en redes privadas)
Get-NetConnectionProfile
Set-NetConnectionProfile -InterfaceAlias "Wi-Fi" -NetworkCategory Private

# 2. Que Ollama escuche en la red local
setx OLLAMA_HOST "0.0.0.0:11434" /M

# 3. Firewall: solo la subred local, solo redes privadas (nunca Internet)
New-NetFirewallRule -DisplayName "Ollama LAN (Viernes)" -Direction Inbound -Protocol TCP -LocalPort 11434 `
  -Action Allow -Profile Private -RemoteAddress LocalSubnet
```

Luego **cierra Ollama desde la bandeja y ábrelo de nuevo** (lee `OLLAMA_HOST` al arrancar) y comprueba:

```powershell
netstat -ano | findstr 11434        # debe decir 0.0.0.0:11434 LISTENING
ipconfig                            # tu IPv4 del Wi-Fi, p. ej. 192.168.1.50
ollama list                         # qwen3:8b (y qwen3:4b)
```

Desde Safari en el iPhone (mismo Wi-Fi) abre `http://192.168.1.50:11434`: debe decir **«Ollama is running»**. Si no abre, revisa Wi-Fi,
perfil de red «Privada», regla de firewall y que no haya aislamiento de clientes en el router.

Conviene fijar la IP del ThinkPad (reserva DHCP en el router) para que no cambie.

### Seguridad

- Ollama **no tiene contraseña**: cualquiera en tu Wi-Fi podría usarlo. Úsalo solo en una red de confianza.
- **No abras ni redirijas el puerto 11434 en el router** y no lo expongas a Internet.
- La regla de firewall limita el acceso a `LocalSubnet` y al perfil Privado.
- Para deshacerlo todo:

```powershell
Remove-NetFirewallRule -DisplayName "Ollama LAN (Viernes)"
[Environment]::SetEnvironmentVariable("OLLAMA_HOST", $null, "Machine")   # y reinicia Ollama
```

## Activarlo en Viernes

1. **Ajustes › Cerebro › Ollama — ThinkPad**.
2. Escribe la IP del ThinkPad (p. ej. `192.168.1.50`) y el puerto `11434`.
3. **Guardar y probar conexión**. La primera vez iOS pide permiso de **Red local**: acepta. Debe decir «Conexión correcta con Ollama … El modelo
   «qwen3:8b» está disponible». Si no, el mensaje dice qué falta (PC apagado, modelo no descargado, firewall…). Toca un modelo de la lista para elegirlo.
4. **Usar Ollama — ThinkPad como cerebro**. Viernes le pide a Ollama que cargue el modelo y lo mantenga en memoria 30 minutos.

Para volver: «Volver al modelo local» (o elige la nube en Ajustes › Cerebro en la nube).

## Rendimiento (medido en el PC de desarrollo, no en tu iPhone)

Medido con Ollama 0.40.16 en un Core i7-1165G7 (4 núcleos, sin GPU dedicada; Ollama corre en CPU), 15,7 GB de RAM, `think: false`, `num_ctx` 8192,
prompt de ≈960 tokens:

| Modelo | Primer token (prompt nuevo) | Primer token (prefijo en caché) | Generación |
|---|---|---|---|
| qwen3:8b | ≈59 s (lectura del prompt ≈17 tok/s) | ≈5 s | ≈2,5–3 tok/s |
| qwen3:4b | ≈52 s, de ellos ≈20 s de carga en frío | ≈3 s | ≈5 tok/s |

- La **primera respuesta tras cargar el modelo** es la más lenta (carga ≈23 s en frío + lectura del prompt). Ollama reutiliza el prefijo del
  prompt entre turnos, así que los mensajes siguientes son mucho más rápidos mientras el modelo siga en memoria.
- Con CPU, una respuesta larga tarda minutos. Un portátil con GPU NVIDIA es mucho más rápido. `qwen3:4b` es más rápido y más flojo.
- Viernes espera hasta 5 minutos sin recibir datos antes de rendirse y avisa en pantalla si el primer texto tarda.

## Lo que NO está probado

- La app en un iPhone real conectada a Ollama por Wi-Fi (ni el permiso de Red local de iOS): lo cubren pruebas de unidad con un servidor de
  prueba y la validación del formato contra el Ollama real de este PC, no una prueba en el dispositivo.
- Herramientas con Qwen3 8B de verdad: el protocolo está probado con respuestas simuladas; cuánto acierta el modelo al usarlas hay que verlo en uso real.
- Imágenes: Qwen3 es solo texto; con Ollama activo las imágenes solo se leen con OCR en el iPhone.
