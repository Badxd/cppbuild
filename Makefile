.PHONY: test report checksums
test:
	tests/run_tests.sh
report: test
	tests/gen_report.sh
checksums:
	find . -type f ! -name SHA256SUMS.txt ! -path './tests/results/*' ! -path './.git/*' -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS.txt
