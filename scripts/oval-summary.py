"""Report CVEs with positive Ubuntu package checks in OpenSCAP's offline results."""

import sys
from pathlib import Path
from xml.etree import ElementTree as ET

feed, results = map(Path, sys.argv[1:])
definitions = "{http://oval.mitre.org/XMLSchema/oval-definitions-5}"
linux_definitions = "{http://oval.mitre.org/XMLSchema/oval-definitions-5#linux}"
oval_results = "{http://oval.mitre.org/XMLSchema/oval-results-5}"

cves_by_definition = {}
package_tests = set()
for _, element in ET.iterparse(feed, events=("end",)):
    if element.tag == definitions + "definition":
        if element.get("class") == "vulnerability":
            advisory = element.find(f"{definitions}metadata/{definitions}advisory")
            cves_by_definition[element.get("id")] = [
                (cve.text, cve.get("priority", "unknown"))
                for cve in advisory.findall(definitions + "cve")
            ]
        element.clear()
    elif element.tag == linux_definitions + "dpkginfo_test":
        package_tests.add(element.get("id"))
        element.clear()
    elif element.tag == definitions + "tests":
        break

matches = set()
for _, element in ET.iterparse(results, events=("end",)):
    if element.tag == oval_results + "definition":
        cves = cves_by_definition.get(element.get("definition_id"), ())
        if element.get("result") == "true" and any(
            criterion.get("result") == "true" and criterion.get("test_ref") in package_tests
            for criterion in element.iter(oval_results + "criterion")
        ):
            matches.update(cves)
        element.clear()
    elif element.tag in {definitions + "definition", definitions + "tests", definitions + "objects"}:
        element.clear()

print("CVE\tUbuntu priority")
for cve, priority in sorted(matches):
    print(f"{cve}\t{priority}")
