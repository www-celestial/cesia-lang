// A page of 20 invoices with html/template, as template.ce: the median of 21 rounds of 500 pages.
package main

import (
	"fmt"
	"html/template"
	"sort"
	"strings"
	"time"
)

type row struct{ ID, Number, Client, Total, State, Label string }

const page = `<!doctype html><html><head><title>Invoices</title></head><body><table>{{range .}}<tr><td><a href="/invoices/{{.ID}}">{{.Number}}</a></td><td>{{.Client}}</td><td class="n">{{.Total}}</td><td><span class="{{.State}}">{{.Label}}</span></td></tr>{{end}}</table></body></html>`

func main() {
	t := template.Must(template.New("p").Parse(page))
	rows := []row{}
	for k := 1; k <= 20; k++ {
		client := fmt.Sprintf("Client %d", k)
		if k%3 == 0 {
			client = "O'Brien & Sons"
		}
		state, label := "due", "Due"
		if k%2 == 0 {
			state, label = "paid", "Paid"
		}
		rows = append(rows, row{fmt.Sprint(1000 + k), fmt.Sprintf("F-2026-%d", k), client, fmt.Sprintf("%d.50", k*17), state, label})
	}
	var b strings.Builder
	times := []float64{}
	for round := 0; round < 21; round++ {
		t0 := time.Now()
		for k := 0; k < 500; k++ {
			b.Reset()
			t.Execute(&b, rows)
		}
		times = append(times, float64(time.Since(t0).Nanoseconds())/500/1000)
	}
	sort.Float64s(times)
	fmt.Printf("go html/template: %.1f us a page, %d bytes\n", times[10], b.Len())
}
