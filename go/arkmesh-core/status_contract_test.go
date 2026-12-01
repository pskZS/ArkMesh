package main

import (
	"encoding/json"
	"os"
	"os/exec"
	"reflect"
	"strings"
	"testing"
)

type statusContractSchema struct {
	Definitions map[string]statusContractDefinition `json:"$defs"`
}

type statusContractDefinition struct {
	GoName     string                            `json:"x-go-name"`
	ArkTSName  string                            `json:"x-arkts-name"`
	Properties map[string]statusContractProperty `json:"properties"`
	Required   []string                          `json:"required"`
}

type statusContractProperty struct {
	Type   string                  `json:"type"`
	GoName string                  `json:"x-go-name"`
	GoType string                  `json:"x-go-type"`
	Items  *statusContractProperty `json:"items"`
	Ref    string                  `json:"$ref"`
}

func readStatusContractSchema(t *testing.T) statusContractSchema {
	t.Helper()
	data, err := os.ReadFile("status_contract.schema.json")
	if err != nil {
		t.Fatalf("读取状态契约 schema: %v", err)
	}
	var schema statusContractSchema
	if err := json.Unmarshal(data, &schema); err != nil {
		t.Fatalf("解析状态契约 schema: %v", err)
	}
	return schema
}

func TestStatusContractMatchesGoJSONTags(t *testing.T) {
	schema := readStatusContractSchema(t)
	types := map[string]reflect.Type{
		"controlStatus": reflect.TypeOf(controlStatus{}),
		"peerBrief":     reflect.TypeOf(peerBrief{}),
		"exitNodeOpt":   reflect.TypeOf(exitNodeOpt{}),
		"pingOutcome":   reflect.TypeOf(pingOutcome{}),
	}
	if len(schema.Definitions) != len(types) {
		t.Fatalf("schema 定义数=%d, Go 契约类型数=%d", len(schema.Definitions), len(types))
	}

	for name, goType := range types {
		t.Run(name, func(t *testing.T) {
			definition, ok := schema.Definitions[name]
			if !ok {
				t.Fatalf("schema 缺少定义 %s", name)
			}
			if definition.GoName != name || definition.ArkTSName == "" {
				t.Fatalf("生成类型名错误: go=%q arkts=%q", definition.GoName, definition.ArkTSName)
			}
			if len(definition.Properties) != goType.NumField() {
				t.Fatalf("schema 字段数=%d, Go 字段数=%d", len(definition.Properties), goType.NumField())
			}
			required := make(map[string]bool, len(definition.Required))
			for _, jsonName := range definition.Required {
				required[jsonName] = true
			}
			seen := make(map[string]bool, goType.NumField())
			for i := 0; i < goType.NumField(); i++ {
				field := goType.Field(i)
				tagParts := strings.Split(field.Tag.Get("json"), ",")
				jsonName := tagParts[0]
				property, ok := definition.Properties[jsonName]
				if !ok {
					t.Errorf("Go 字段 %s 的 JSON 字段 %q 不在 schema 中", field.Name, jsonName)
					continue
				}
				seen[jsonName] = true
				if property.GoName != field.Name {
					t.Errorf("%s: schema Go 字段名=%q, 实际=%q", jsonName, property.GoName, field.Name)
				}
				if required[jsonName] {
					if len(tagParts) != 1 {
						t.Errorf("%s: 必填字段不应有 omitempty, tag=%q", jsonName, field.Tag.Get("json"))
					}
				} else if len(tagParts) != 2 || tagParts[1] != "omitempty" {
					t.Errorf("%s: 可选字段必须有且仅有 omitempty, tag=%q", jsonName, field.Tag.Get("json"))
				}
				assertStatusContractType(t, schema, field.Type, jsonName, property)
			}
			for jsonName := range definition.Properties {
				if !seen[jsonName] {
					t.Errorf("schema 字段 %s 没有对应的 Go 字段", jsonName)
				}
			}
		})
	}
}

func assertStatusContractType(t *testing.T, schema statusContractSchema, goType reflect.Type, field string, property statusContractProperty) {
	t.Helper()
	switch property.Type {
	case "string":
		if goType.Kind() != reflect.String {
			t.Errorf("%s: schema string 对应 Go 类型 %s", field, goType)
		}
	case "boolean":
		if goType.Kind() != reflect.Bool {
			t.Errorf("%s: schema boolean 对应 Go 类型 %s", field, goType)
		}
	case "integer":
		if goType.Name() != property.GoType {
			t.Errorf("%s: schema Go 整数类型=%q, 实际=%q", field, property.GoType, goType.Name())
		}
	case "array":
		if goType.Kind() != reflect.Slice {
			t.Errorf("%s: schema array 对应 Go 类型 %s", field, goType)
			return
		}
		if property.Items == nil {
			t.Errorf("%s: schema array 缺少 items", field)
			return
		}
		if property.Items.Type == "string" {
			if goType.Elem().Kind() != reflect.String {
				t.Errorf("%s: string array 对应 Go 元素类型 %s", field, goType.Elem())
			}
			return
		}
		const refPrefix = "#/$defs/"
		if !strings.HasPrefix(property.Items.Ref, refPrefix) {
			t.Errorf("%s: 无效数组元素引用 %q", field, property.Items.Ref)
			return
		}
		definition, ok := schema.Definitions[strings.TrimPrefix(property.Items.Ref, refPrefix)]
		if !ok || goType.Elem().Name() != definition.GoName {
			t.Errorf("%s: 数组引用=%q, Go 元素类型=%s", field, property.Items.Ref, goType.Elem())
		}
	default:
		t.Errorf("%s: 未知 schema 类型 %q", field, property.Type)
	}
}

func TestStatusContractGeneratedGolden(t *testing.T) {
	cmd := exec.Command("node", "generate_status_contract.js", "--check")
	output, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("生成物与 schema 不同步: %v\n%s", err, output)
	}
}
