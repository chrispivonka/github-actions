# Sample image for the CI self-tests: linted with hadolint and built (never pushed).
FROM busybox:1.37
COPY greet.sh /usr/local/bin/greet
USER nobody
ENTRYPOINT ["/usr/local/bin/greet"]
