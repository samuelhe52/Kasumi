# Native diagrams

## Flowchart

```mermaid
flowchart LR
  A([Open a document]) --> B{Ready?}
  B -->|Yes| C[Read and annotate]
  B -->|No| D[(Load resources)]
  D --> B
```

## Sequence

```mermaid
sequenceDiagram
  participant R as Reader
  participant C as Core
  R->>+C: Lay out document
  Note over R,C: Native text and vector drawing
  alt Cached
    C-->>R: Reuse scene
  else Changed
    C-->>R: Rebuild scene
  end
  C-->>-R: Ready
```

## Pie

```mermaid
pie showData title Reading time
  "Books" : 45
  "Articles" : 35
  "Notes" : 20
```

## Mindmap

```mermaid
mindmap
  root((Reading))
    Documents
      Markdown
      Plain text
    Rendering
      Math
      Diagrams
```

## Tree

```mermaid
treeView-beta
  Library
    Books
      Chapter one
      Chapter two
    Notes
```

## State

```mermaid
stateDiagram-v2
  [*] --> Idle
  Idle --> Reading: open
  Reading --> Idle: close
  Idle --> [*]
```

## Class

```mermaid
classDiagram
  class Document {
    +String title
    +open()
  }
  Document <|-- Markdown
```

## Entity relationships

```mermaid
erDiagram
  LIBRARY ||--o{ DOCUMENT : contains
  DOCUMENT {
    string title
    int pages
  }
```

## Gantt

```mermaid
gantt
    dateFormat X
    axisFormat %Ss
    section First
    Recording    :0, 5
    Decoding     :5, 8
    AI cleanup   :8, 12
    Paste        :12, 13
    section Second
    Recording    :5, 10
    Decoding     :10, 12
    AI cleanup   :12, 14
    Paste        :14, 15
```

```mermaid
gantt
    title Release schedule
    dateFormat YYYY-MM-DD
    axisFormat %b %d
    excludes weekends
    section Development
    Design     :done, design, 2026-01-01, 2d
    Build      :active, build, after design, 3d
    section Launch
    Review     :crit, review, after build, 2d
    Ship       :milestone, after review, 0d
```

## Unsupported syntax

```mermaid
timeline
  2026 : Release
```

## Invalid syntax

```mermaid
graph LR
  A[
```
