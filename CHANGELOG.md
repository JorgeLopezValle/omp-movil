# Cambios

## 1.1 — 25 de octubre de 2026

- Aplicado el paquete `omp-diseno.zip`: paleta adaptativa, listas redondeadas con estados y agrupación temporal, hojas y nuevo icono.
- Apariencia Sistema, Oscuro y Claro; ajustes con borradores, prueba de conexión y guardado explícito.
- Chat con tema Markdown, código copiable, razonamiento plegado, cola y compositor rediseñados.
- Agrupación de herramientas consecutivas, también entre mensajes del agente. Las herramientas en ejecución o con error permanecen visibles al plegar; las salidas largas tienen acceso completo.
- Preguntas con recomendación, selección única/múltiple y texto libre; cambiar de pregunta cierra el teclado. No se envían formularios incompletos.
- Verificación de interfaz con XCTest en un simulador de iPhone y servidor HTTP local de datos sintéticos (`ios/Smoke/fixture_server.py`). No se usan sesiones ni credenciales reales en CI.

La app continúa usando la misma pasarela y el mismo token. La IPA se distribuye sin firmar. Las duraciones, las métricas de tokens y las acciones de eliminar mensajes de cola del mockup no se inventan: la pasarela actual no las suministra.
