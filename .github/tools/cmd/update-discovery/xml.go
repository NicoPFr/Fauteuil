package main

import (
	"encoding/xml"
	"fmt"
	"slices"
	"strings"
)

const xmlNS = "http://www.w3.org/XML/1998/namespace"

type element struct {
	XMLName  xml.Name
	Attrs    []xml.Attr `xml:",any,attr"`
	Text     string     `xml:",chardata"`
	Children []element  `xml:",any"`
}

func xmlName(namespace, local string) xml.Name {
	return xml.Name{Space: namespace, Local: local}
}

func textElement(namespace, name, value string) element {
	return element{XMLName: xmlName(namespace, name), Text: value}
}

func declaration(attr xml.Attr) bool {
	return attr.Name.Space == "xmlns" || attr.Name == xmlName("", "xmlns")
}

// Keep the site's existing XML declaration, namespace prefixes and empty tags,
// which encoding/xml's default serializer renders differently.
func render(root element) []byte {
	prefixes := make(map[string]string)
	namespaces := []string{}
	add := func(name xml.Name) {
		ns := name.Space
		if _, seen := prefixes[ns]; ns == "" || seen {
			return
		}
		switch ns {
		case root.XMLName.Space:
			prefixes[ns] = ""
		case imageNS:
			prefixes[ns] = "image"
		case alternateNS:
			prefixes[ns] = "xhtml"
		case xmlNS:
			prefixes[ns] = "xml"
			return
		default:
			prefixes[ns] = fmt.Sprintf("ns%d", len(namespaces))
		}
		namespaces = append(namespaces, ns)
	}
	var visit func(element)
	visit = func(node element) {
		add(node.XMLName)
		for _, attr := range node.Attrs {
			if !declaration(attr) {
				add(attr.Name)
			}
		}
		for _, child := range node.Children {
			visit(child)
		}
	}
	visit(root)
	slices.SortFunc(namespaces, func(first, second string) int {
		return strings.Compare(prefixes[first], prefixes[second])
	})
	var declarations strings.Builder
	for _, ns := range namespaces {
		prefix := prefixes[ns]
		key := "xmlns"
		if prefix != "" {
			key += ":" + prefix
		}
		fmt.Fprintf(&declarations, ` %s="%s"`, key, attrEscaper.Replace(ns))
	}

	var out strings.Builder
	out.WriteString("<?xml version='1.0' encoding='utf-8'?>\n")
	writeElement(&out, root, prefixes, 0, declarations.String())
	return []byte(out.String())
}

var (
	textEscaper = strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;")
	attrEscaper = strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;",
		"\r", "&#13;", "\n", "&#10;", "\t", "&#09;")
)

func writeElement(out *strings.Builder, node element, prefixes map[string]string, depth int, declarations string) {
	name := node.XMLName.Local
	if prefix := prefixes[node.XMLName.Space]; prefix != "" {
		name = prefix + ":" + name
	}
	indent := strings.Repeat("  ", depth)
	out.WriteString(indent + "<" + name + declarations)
	for _, attr := range node.Attrs {
		if declaration(attr) {
			continue
		}
		key := attr.Name.Local
		prefix := prefixes[attr.Name.Space]
		if prefix != "" {
			key = prefix + ":" + key
		}
		fmt.Fprintf(out, ` %s="%s"`, key, attrEscaper.Replace(attr.Value))
	}
	if node.Text == "" && len(node.Children) == 0 {
		out.WriteString(" />")
		return
	}
	out.WriteByte('>')
	if len(node.Children) != 0 && strings.TrimSpace(node.Text) == "" {
		for _, child := range node.Children {
			out.WriteByte('\n')
			writeElement(out, child, prefixes, depth+1, "")
		}
		out.WriteString("\n" + indent)
	} else {
		out.WriteString(textEscaper.Replace(node.Text))
	}
	out.WriteString("</" + name + ">")
}
