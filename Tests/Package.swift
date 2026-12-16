// swift-tools-version:5.9
import PackageDescription
let package = Package(name:"Check",dependencies:[.package(path:"swift-crypto")],targets:[
    .target(name:"CSupport",publicHeadersPath:".",linkerSettings:[.linkedLibrary("crypto")]),
    .executableTarget(name:"Check",dependencies:["CSupport",.product(name:"Crypto",package:"swift-crypto")])
])
