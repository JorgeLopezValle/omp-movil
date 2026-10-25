import SwiftUI

extension Color {
    enum omp {
        static let fondo = Color("fondo")
        static let superficie = Color("superficie")
        static let elevada = Color("superficieElevada")
        static let burbujaUsuario = Color("burbujaUsuario")
        static let separador = Color("separador")
        static let codigoFondo = Color("codigoFondo")
        static let texto = Color("textoPrincipal")
        static let texto2 = Color("textoSecundario")
        static let texto3 = Color("textoTerciario")
        static let acento = Color("AccentColor")
        static let acentoTexto = Color("acentoTexto")
        static let sobreAcento = Color("sobreAcento")
        static let veloAcento = Color("veloAcento")
        static let exito = Color("exito")
        static let aviso = Color("aviso")
        static let error = Color("error")
        static let parar = Color("parar")
    }
}

extension View {
    func ompScreen() -> some View {
        self
            .foregroundStyle(Color.omp.texto)
            .tint(Color.omp.acento)
            .background(Color.omp.fondo.ignoresSafeArea())
            .toolbarBackground(Color.omp.fondo, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }

    func ompSheet() -> some View {
        self
            .foregroundStyle(Color.omp.texto)
            .tint(Color.omp.acento)
            .presentationBackground(Color.omp.superficie)
            .presentationCornerRadius(28)
            .presentationDragIndicator(.visible)
    }
}
