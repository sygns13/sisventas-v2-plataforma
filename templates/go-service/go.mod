module github.com/sygns13/sisventas-v2-plantillasvc

go 1.26.0

// libs-go se toma del directorio hermano (sisventas-v2/libs-go) mientras no
// se publiquen versiones etiquetadas (01-plataforma T7; se revisa en T8).
replace github.com/sygns13/sisventas-v2-libs-go => ../libs-go

require github.com/sygns13/sisventas-v2-libs-go v0.0.0-00010101000000-000000000000
