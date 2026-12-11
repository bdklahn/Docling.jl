using Docling
using Test
using Aqua
using JET

@testset "Docling.jl" begin
    @testset "Code quality (Aqua.jl)" begin
        Aqua.test_all(Docling)
    end
    @testset "Code linting (JET.jl)" begin
        JET.test_package(Docling; target_defined_modules = true)
    end
    # Write your tests here.
end
