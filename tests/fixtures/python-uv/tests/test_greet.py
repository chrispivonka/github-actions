from fixture import greet


def test_greet() -> None:
    assert greet("uv") == "Hello, uv!"
