.PHONY: test lint coverage report evidence checksums
test:
	tests/run_tests.sh
lint:
	tests/lint.sh
coverage:
	tests/coverage.sh
report: test
	tests/gen_report.sh
evidence:
	tests/gen_report.sh test-results.tsv tests/results-archive/isolation-check.tsv tests/results-archive/optional.tsv

checksums:
	find . -type f ! -name SHA256SUMS.txt ! -path './tests/results/*' ! -path './.git/*' -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS.txt
