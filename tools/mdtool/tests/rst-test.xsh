use markdown_anchors as anchors
use rst_anchors as rst

let source = r"""Welcome
=======

.. _named target:

Inline _`other target`.

.. code-block:: sh

   :caption: hidden

   echo 'not a target'
   .. _fake code anchor:

Section
-------

Example::

   .. _fake literal anchor:

``not _`a masked anchor```
"""
let parsed = rst.headings(source)
assert parsed.headings == [
  anchors.Heading(line: 1, level: 1, slug: "welcome", title: "Welcome"),
  anchors.Heading(line: 15, level: 2, slug: "section", title: "Section"),
]
assert parsed.extra == ["named-target", "other-target"]
assert rst.scan(source).shell == [12, 13]
let over = rst.headings("=======\nÉlan 42\n=======\n\nNext\n----\n\nOther\n-----")
assert over.headings == [
  anchors.Heading(line: 2, level: 1, slug: "elan-42", title: "Élan 42"),
  anchors.Heading(line: 5, level: 2, slug: "next", title: "Next"),
  anchors.Heading(line: 8, level: 2, slug: "other", title: "Other"),
]
assert rst.scan(">>> print(1)\n1\n\nNot doctest").clean == ["", "", "", "Not doctest"]
print "mdtool RST anchors passed"
