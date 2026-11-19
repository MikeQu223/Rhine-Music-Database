execute_process(
    COMMAND "/home/aibeto/code/Rhine-Music-Database/output/qt-build/ffx_sc_port/bin/ffx_sc"
        "-glslangexe=/home/aibeto/code/Rhine-Music-Database/output/qt-build/glslang/StandAlone/glslang"
        "-num-threads=4"
        "-reflection"
        "-deps=gcc"
        "-DFFX_GPU=1"
        "-compiler=glslang"
        "-e"
        "CS"
        "--target-env"
        "vulkan1.2"
        "-S"
        "comp"
        "-Os"
        "-DFFX_GLSL=1"
        "-DFFX_OPTICALFLOW_OPTION_HDR_COLOR_INPUT={0,1}"
        "-name=ffx_opticalflow_compute_optical_flow_advanced_pass_v5_wave64_16bit"
        "-DFFX_HALF=1"
        "-I/home/aibeto/code/Rhine-Music-Database/FidelityFX-SDK/sdk/include/FidelityFX/gpu"
        "-I/home/aibeto/code/Rhine-Music-Database/FidelityFX-SDK/sdk/include/FidelityFX/gpu/opticalflow"
        "-output=/home/aibeto/code/Rhine-Music-Database/generated/ffx_shaders/vk"
        "/home/aibeto/code/Rhine-Music-Database/FidelityFX-SDK/sdk/src/backends/vk/shaders/opticalflow/ffx_opticalflow_compute_optical_flow_advanced_pass_v5.glsl"
    RESULT_VARIABLE rhine_ffx_result
    ECHO_OUTPUT_VARIABLE
    ECHO_ERROR_VARIABLE)
if(NOT rhine_ffx_result EQUAL 0)
    message(FATAL_ERROR "ffx_shader_compiler failed for ffx_opticalflow_compute_optical_flow_advanced_pass_v5_wave64_16bit (exit ${rhine_ffx_result})")
endif()
