execute_process(
    COMMAND "/home/aibeto/code/Rhine-Music-Database/output/qt-build/ffx_sc_port/bin/ffx_sc"
        "-glslangexe=/home/aibeto/code/Rhine-Music-Database/output/qt-build/glslang/StandAlone/glslang"
        "-num-threads=4"
        "-reflection"
        "-deps=gcc"
        "-DFFX_GPU=1"
        "-DFFX_FRAMEINTERPOLATION_OPTION_UPSAMPLE_SAMPLERS_USE_DATA_HALF=0"
        "-DFFX_FRAMEINTERPOLATION_OPTION_ACCUMULATE_SAMPLERS_USE_DATA_HALF=0"
        "-DFFX_FRAMEINTERPOLATION_OPTION_REPROJECT_SAMPLERS_USE_DATA_HALF=1"
        "-DFFX_FRAMEINTERPOLATION_OPTION_POSTPROCESSLOCKSTATUS_SAMPLERS_USE_DATA_HALF=0"
        "-DFFX_FRAMEINTERPOLATION_OPTION_UPSAMPLE_USE_LANCZOS_TYPE=2"
        "-compiler=glslang"
        "-e"
        "CS"
        "--target-env"
        "vulkan1.2"
        "-S"
        "comp"
        "-Os"
        "-DFFX_GLSL=1"
        "-DFFX_FRAMEINTERPOLATION_OPTION_LOW_RES_MOTION_VECTORS={0,1}"
        "-DFFX_FRAMEINTERPOLATION_OPTION_JITTER_MOTION_VECTORS={0,1}"
        "-DFFX_FRAMEINTERPOLATION_OPTION_INVERTED_DEPTH={0,1}"
        "-name=ffx_frameinterpolation_compute_game_vector_field_inpainting_pyramid_pass_wave64_16bit"
        "-DFFX_HALF=1"
        "-I/home/aibeto/code/Rhine-Music-Database/FidelityFX-SDK/sdk/include/FidelityFX/gpu"
        "-I/home/aibeto/code/Rhine-Music-Database/FidelityFX-SDK/sdk/include/FidelityFX/gpu/frameinterpolation"
        "-output=/home/aibeto/code/Rhine-Music-Database/generated/ffx_shaders/vk"
        "/home/aibeto/code/Rhine-Music-Database/FidelityFX-SDK/sdk/src/backends/vk/shaders/frameinterpolation/ffx_frameinterpolation_compute_game_vector_field_inpainting_pyramid_pass.glsl"
    RESULT_VARIABLE rhine_ffx_result
    ECHO_OUTPUT_VARIABLE
    ECHO_ERROR_VARIABLE)
if(NOT rhine_ffx_result EQUAL 0)
    message(FATAL_ERROR "ffx_shader_compiler failed for ffx_frameinterpolation_compute_game_vector_field_inpainting_pyramid_pass_wave64_16bit (exit ${rhine_ffx_result})")
endif()
