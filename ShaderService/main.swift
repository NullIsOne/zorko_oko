import Foundation
import ZorkoShaderCompiler

// XPC-сервис компиляции чужих шейдеров. Живёт в ZorkoOko.app/Contents/XPCServices, запускается системой по запросу
// приложения и сам завершается без дела. Вся логика — в модуле ZorkoShaderCompiler, она под тестами.
let service = ShaderCompilerService()
let listener = NSXPCListener.service()
listener.delegate = service
listener.resume()
