from flask import Flask, request, jsonify
import os
import socket
import time
import random
import logging
from datetime import datetime
from markupsafe import escape

# OpenTelemetry
from opentelemetry import trace
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor
from opentelemetry.exporter.otlp.proto.grpc.trace_exporter import OTLPSpanExporter
from opentelemetry.instrumentation.flask import FlaskInstrumentor
from opentelemetry.sdk.resources import Resource

# Настройка логирования
logging.basicConfig(
    level=logging.INFO,
    format='%(asctime)s - %(name)s - %(levelname)s - %(message)s'
)
logger = logging.getLogger("logger-ot")

# Инициализация OpenTelemetry
resource = Resource.create({
    "service.name": os.getenv("OTEL_SERVICE_NAME", "logger-ot"),
    "service.version": "1.0.0",
    "host.name": socket.gethostname()
})
trace.set_tracer_provider(TracerProvider(resource=resource))

otlp_endpoint = os.getenv("OTEL_EXPORTER_OTLP_ENDPOINT", "http://otel-collector.monitoring:4317")
otlp_exporter = OTLPSpanExporter(endpoint=otlp_endpoint, insecure=True)
trace.get_tracer_provider().add_span_processor(BatchSpanProcessor(otlp_exporter))

app = Flask(__name__)
FlaskInstrumentor().instrument_app(app)
tracer = trace.get_tracer(__name__)


def get_client_ip():
    """Получить реальный IP клиента (с учётом X-Forwarded-For от Ingress)"""
    real_ip = request.headers.get('X-Real-IP')
    if real_ip:
        return real_ip.strip()
    return request.remote_addr or 'unknown'


@app.route('/')
def home():
    with tracer.start_as_current_span("home-request") as span:
        span.set_attribute("http.client_ip", get_client_ip())
        trace_id_str = format(span.get_span_context().trace_id, '032x')
        logger.info(f"Home accessed from {get_client_ip()} | trace_id={trace_id_str}")
        
        # Небольшая задержка для демонстрации трассировки
        time.sleep(random.uniform(0.05, 0.2))
        
        # Собираем информацию о запросе
        request_info = {
            "client_ip": get_client_ip(),
            "user_agent": request.headers.get('User-Agent', 'unknown'),
            "method": request.method,
            "path": request.path,
            "query_string": request.query_string.decode('utf-8') or '-',
            "host": request.host,
            "referer": request.headers.get('Referer', '-'),
            "accept_language": request.headers.get('Accept-Language', '-'),
            "pod_hostname": socket.gethostname(),
            "pod_ip": socket.gethostbyname(socket.gethostname()),
            "timestamp": datetime.now().strftime('%Y-%m-%d %H:%M:%S'),
            "trace_id": format(span.get_span_context().trace_id, '032x'),
        }
        
        request_info = {k: str(escape(v)) for k, v in request_info.items()}

        # Красивая HTML-страница
        html = f"""<!DOCTYPE html>
<html lang="ru">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>logger-ot — Request Inspector</title>
    <link rel="icon" href="data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 viewBox=%220 0 100 100%22><text y=%22.9em%22 font-size=%2290%22>📡</text></svg>">
    <style>
        * {{ margin: 0; padding: 0; box-sizing: border-box; }}
        body {{
            font-family: 'JetBrains Mono', 'Courier New', monospace;
            background: #0d1117;
            color: #c9d1d9;
            padding: 20px;
            min-height: 100vh;
        }}
        .container {{
            max-width: 900px;
            margin: 0 auto;
        }}
        h1 {{
            color: #58a6ff;
            font-size: 2em;
            margin-bottom: 10px;
            border-bottom: 2px solid #30363d;
            padding-bottom: 10px;
        }}
        .subtitle {{
            color: #8b949e;
            margin-bottom: 30px;
            font-size: 0.9em;
        }}
        .card {{
            background: #161b22;
            border: 1px solid #30363d;
            border-radius: 8px;
            padding: 20px;
            margin-bottom: 20px;
        }}
        .card h2 {{
            color: #7ee787;
            font-size: 1.1em;
            margin-bottom: 15px;
            display: flex;
            align-items: center;
            gap: 8px;
        }}
        .row {{
            display: flex;
            padding: 8px 0;
            border-bottom: 1px solid #21262d;
        }}
        .row:last-child {{ border-bottom: none; }}
        .key {{
            color: #ff7b72;
            min-width: 180px;
            font-weight: bold;
        }}
        .value {{
            color: #c9d1d9;
            word-break: break-all;
            flex: 1;
        }}
        .trace-id {{
            font-family: monospace;
            color: #d2a8ff;
            background: #21262d;
            padding: 2px 6px;
            border-radius: 4px;
        }}
        .status {{
            display: inline-block;
            background: #238636;
            color: white;
            padding: 2px 8px;
            border-radius: 4px;
            font-size: 0.8em;
        }}
        .links {{
            margin-top: 20px;
            padding: 15px;
            background: #161b22;
            border-radius: 8px;
            border: 1px solid #30363d;
        }}
        .links a {{
            color: #58a6ff;
            text-decoration: none;
            margin-right: 20px;
        }}
        .links a:hover {{ text-decoration: underline; }}
    </style>
</head>
<body>
    <div class="container">
        <h1>📡 logger-ot</h1>
        <p class="subtitle">Request Inspector • OpenTelemetry-powered • <span class="status">● LIVE</span></p>

        <div class="card">
            <h2>🌐 Информация о клиенте</h2>
            <div class="row"><span class="key">IP-адрес:</span><span class="value">{request_info['client_ip']}</span></div>
            <div class="row"><span class="key">User-Agent:</span><span class="value">{request_info['user_agent']}</span></div>
            <div class="row"><span class="key">Accept-Language:</span><span class="value">{request_info['accept_language']}</span></div>
            <div class="row"><span class="key">Referer:</span><span class="value">{request_info['referer']}</span></div>
        </div>

        <div class="card">
            <h2>📦 HTTP-запрос</h2>
            <div class="row"><span class="key">Метод:</span><span class="value">{request_info['method']}</span></div>
            <div class="row"><span class="key">Путь:</span><span class="value">{request_info['path']}</span></div>
            <div class="row"><span class="key">Query String:</span><span class="value">{request_info['query_string']}</span></div>
            <div class="row"><span class="key">Host:</span><span class="value">{request_info['host']}</span></div>
        </div>

        <div class="card">
            <h2>🐳 Информация о поде</h2>
            <div class="row"><span class="key">Hostname:</span><span class="value">{request_info['pod_hostname']}</span></div>
            <div class="row"><span class="key">Pod IP:</span><span class="value">{request_info['pod_ip']}</span></div>
            <div class="row"><span class="key">Время ответа:</span><span class="value">{request_info['timestamp']}</span></div>
        </div>

        <div class="card">
            <h2>🔍 Трассировка (OpenTelemetry)</h2>
            <div class="row"><span class="key">Trace ID:</span><span class="value"><span class="trace-id">{request_info['trace_id']}</span></span></div>
            <div class="row"><span class="key">Сервис:</span><span class="value">logger-ot v1.0.0</span></div>
            <div class="row"><span class="key">Экспортер:</span><span class="value">OTLP → Jaeger</span></div>
        </div>

        <div class="links">
            <a href="/logger/api/headers">📋 Все заголовки (JSON)</a>
            <a href="/logger/health">💚 Health Check</a>
            <a href="/logger/api/env">🔧 Переменные окружения</a>
        </div>
    </div>
</body>
</html>"""
        return html


@app.route('/api/headers')
def headers():
    with tracer.start_as_current_span("headers-api"):
        logger.info("Headers API accessed")
        return jsonify({
            "headers": {k: v for k, v in request.headers if k.lower() not in ("cookie", "authorization")},
            "pod_hostname": socket.gethostname(),
            "timestamp": datetime.now().isoformat()
        })


@app.route('/api/env')
def env():
    with tracer.start_as_current_span("env-api"):
        logger.info("Env API accessed")
        # Показываем только безопасные переменные
        safe_keys = ['HOSTNAME', 'OTEL_SERVICE_NAME', 'OTEL_EXPORTER_OTLP_ENDPOINT', 'PATH', 'PYTHON_VERSION']
        env_info = {k: os.getenv(k, '') for k in safe_keys if os.getenv(k)}
        return jsonify({
            "environment": env_info,
            "pod_hostname": socket.gethostname()
        })


@app.route('/health')
def health():
    return jsonify({
        "status": "ok",
        "service": "logger-ot",
        "version": "1.0.0",
        "hostname": socket.gethostname()
    }), 200


if __name__ == '__main__':
    logger.info("🚀 logger-ot starting on port 5000")
    app.run(host='0.0.0.0', port=5000)
