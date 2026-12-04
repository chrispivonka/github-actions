package fixture

import "testing"

func TestGreet(t *testing.T) {
	if got := Greet("go"); got != "Hello, go!" {
		t.Fatalf("Greet() = %q", got)
	}
}
