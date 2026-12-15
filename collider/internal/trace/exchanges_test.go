package trace

import (
	"fmt"
	"testing"
	"time"
)

func TestExchangesUsePublicationAndWaitAcrossOneAttempt(t *testing.T) {
	start := time.Unix(0, 0)
	producer := Run{Header: Header{ID: "p", Attempt: "5-1", Started: start}}
	reader := Run{Header: Header{ID: "r", Attempt: "5-1", Started: start.Add(time.Second)}}
	const second = int64(time.Second)
	for i := 1; i <= 20; i++ {
		task := fmt.Sprint(i)
		producer.Events = append(producer.Events, Event{Kind: KindEnd, Span: SpanPublish, Task: task, At: 2 * second}, Event{Kind: KindTask, Task: task, At: 3 * second, Result: &Task{Key: task, State: "executed"}})
		reader.Events = append(reader.Events, Event{Kind: KindEnd, Span: SpanAwait, Task: task, At: int64(i+1) * second, DispatchWait: second, Requests: 2}, Event{Kind: KindTask, Task: task, At: int64(i+2) * second, Result: &Task{Key: task, State: "hit"}})
	}
	x := Summarize([]Run{reader, producer}).Exchanges
	if x == nil || len(x.Samples) != 20 || *x.Median != 10.5 || *x.P95 != 19 || x.Samples[0].Queue != 1 || x.Samples[0].Requests != 2 {
		t.Fatalf("joined %+v", x)
	}
	another := producer
	another.Header.ID = "p2"
	another.Header.Attempt = "5-2"
	reader.Events[0].At = 0
	reader.Events[2].Start = 2 * second
	reader.Events[5].Result.Key = "different"
	x = Summarize([]Run{reader, producer, another}).Exchanges
	if x.Inversions != 1 || x.Missing != 1 || x.Late != 1 || x.Ambiguous != 0 || x.P95 != nil || len(x.Samples) != 18 {
		t.Fatalf("mismatches %+v", x)
	}
	another.Header.Attempt = "5-1"
	x = Summarize([]Run{reader, producer, another}).Exchanges
	if x.Ambiguous != 19 || x.Missing != 1 || x.Median != nil {
		t.Fatalf("duplicates %+v", x)
	}
}
