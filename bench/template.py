# A page of 20 invoices with Jinja2 (autoescape on), as template.ce: the median of 21 rounds of 500 pages.
import time
from jinja2 import Environment

page = '<!doctype html><html><head><title>Invoices</title></head><body><table>{% for r in rows %}<tr><td><a href="/invoices/{{ r.id }}">{{ r.number }}</a></td><td>{{ r.client }}</td><td class="n">{{ r.total }}</td><td><span class="{{ r.state }}">{{ r.label }}</span></td></tr>{% endfor %}</table></body></html>'
t = Environment(autoescape=True).from_string(page)
rows = [{"id": str(1000 + k), "number": f"F-2026-{k}", "client": "O'Brien & Sons" if k % 3 == 0 else f"Client {k}", "total": f"{k * 17}.50",
         "state": "paid" if k % 2 == 0 else "due", "label": "Paid" if k % 2 == 0 else "Due"} for k in range(1, 21)]
times = []
for _ in range(21):
    t0 = time.perf_counter()
    for _ in range(500):
        out = t.render(rows=rows)
    times.append((time.perf_counter() - t0) / 500 * 1e6)
times.sort()
print(f"jinja2: {times[10]:.1f} us a page, {len(out.encode())} bytes")
